import SwiftUI
#if os(macOS)
import AppKit
#endif

private enum LaunchHomeMainContent {
    case recent
    case whatsNew
}

// MARK: - Main View

struct RelayLaunchScreenView: View {
    let onOpenRecent: (URL) -> Void
    let onNewDashboard: (CGSize) -> Void
    let onOpenFile: () -> Void
    var onStartSetupWizard: (() -> Void)? = nil
    var onOpenSettings: (() -> Void)? = nil
    var onQuit: (() -> Void)? = nil
    var onClose: (() -> Void)? = nil

    @ObservedObject private var recentDocs = DashboardRecentDocumentsStore.shared
    @ObservedObject private var whatsNewStore = WhatsNewStore.shared
    @ObservedObject private var saveState = DashboardSaveState.shared
    @AppStorage("relay_startup_file_bookmark") private var startupFileBookmarkData: Data = Data()
    @AppStorage("relay_startup_file_name") private var startupFileName: String = ""

    @State private var showingNewDashboardSheet = false
    @State private var mainAreaContent: LaunchHomeMainContent = .recent
    @State private var filterText = ""
    @State private var sortNewest = true
    @State private var cardWidth: CGFloat = 0

    private var isNarrow: Bool { LaunchCardLayout.isNarrow(cardWidth) }

    var body: some View {
        Group {
            if isNarrow {
                VStack(spacing: 0) {
                    narrowHeader
                    Divider()
                    mainArea
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            } else {
                HStack(spacing: 0) {
                    sidebar
                    Divider()
                    mainArea
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
        #if os(macOS)
        .frame(width: 860, height: 540)
        #else
        // A card like the Mac's, not a sheet that fills the iPad. Narrower than the
        // Mac's 860 so it still fits an 11-inch iPad held upright; where the system
        // can't fit it and shows a full-size sheet instead, it fills that sheet, down to
        // the narrowest iPad window.
        .frame(minWidth: 320, idealWidth: 720, maxWidth: .infinity,
               minHeight: 480, idealHeight: 540, maxHeight: .infinity)
        .presentationSizing(.fitted)
        #endif
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { cardWidth = $0 }
        .sheet(isPresented: $showingNewDashboardSheet) { newDashboardSheetContent }
        .overlay(alignment: .topTrailing) {
            if saveState.hasRealDocument, let onClose {
                closeButton(action: onClose)
            }
        }
    }

    private var newDashboardSheetContent: some View {
        LaunchNewDashboardSheet { size in
            showingNewDashboardSheet = false
            onNewDashboard(size)
        }
    }

    /// Horizontal footprint (button width + its outer padding) that other trailing-edge
    /// content — like the Recent filter field — must yield so the close button below
    /// doesn't overlap it.
    fileprivate static let closeButtonReservedWidth: CGFloat = 40

    /// Closes Home back to the dashboard behind it. Only shown once a real
    /// dashboard exists (see `DashboardSaveState.hasRealDocument`) — closing into
    /// the pristine auto-generated blank dashboard from a fresh launch would be confusing.
    private func closeButton(action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: "xmark")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.secondary)
                .frame(width: 22, height: 22)
                .background(.quaternary, in: Circle())
                .frame(minWidth: 28, minHeight: 28)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(9)
        .help("Close Home")
        .accessibilityLabel("Close Home")
    }

    // MARK: - Sidebar

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            sidebarLogo
                .padding(.horizontal, 16)
                .padding(.top, 20)
                .padding(.bottom, 16)

            VStack(spacing: 6) {
                newDashboardButton
                openFileButton
            }
            .padding(.horizontal, 12)

            Divider().padding(.vertical, 14)

            VStack(spacing: 2) {
                navItems(fillWidth: true)
            }

            Spacer(minLength: 12)

#if os(macOS)
            // Startup files are macOS-only (they need a security-scoped bookmark), so
            // iPad doesn't advertise them.
            if !startupFileName.isEmpty {
                startupFileChip
                    .padding(.horizontal, 12)
                    .padding(.bottom, 10)
            }

            if let onQuit {
                LaunchSidebarNavItem(label: "Quit Relay", icon: "power", isMuted: true, action: onQuit)
                    .padding(.bottom, 12)
            }
#endif
        }
        .frame(width: 200)
        .background(.regularMaterial)
    }

    /// The sidebar's contents above the main area instead of beside it.
    private var narrowHeader: some View {
        VStack(alignment: .leading, spacing: 12) {
            sidebarLogo
                .padding(.horizontal, 4)
            HStack(spacing: 8) {
                newDashboardButton
                // Its own width, so the longer title beside it isn't shortened.
                openFileButton
                    .fixedSize(horizontal: true, vertical: false)
            }
            HStack(spacing: 4) {
                navItems(fillWidth: false)
            }
            .labelStyle(.titleOnly)
        }
        .padding(.horizontal, 12)
        .padding(.top, 16)
        .padding(.bottom, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.regularMaterial)
    }

    private var newDashboardButton: some View {
        Button {
            showingNewDashboardSheet = true
        } label: {
            Label("New Dashboard…", systemImage: "plus")
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .buttonStyle(LaunchSidebarButtonStyle(prominence: .primary))
    }

    private var openFileButton: some View {
        Button(action: onOpenFile) {
            Label("Open File…", systemImage: "arrow.up.doc")
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .buttonStyle(LaunchSidebarButtonStyle(prominence: .secondary))
    }

    @ViewBuilder
    private func navItems(fillWidth: Bool) -> some View {
        LaunchSidebarNavItem(label: "Home", icon: "house", isActive: mainAreaContent == .recent, fillsWidth: fillWidth) {
            mainAreaContent = .recent
        }
        if !whatsNewStore.visibleReleases.isEmpty {
            LaunchSidebarNavItem(
                label: "What’s New", icon: "sparkles", isActive: mainAreaContent == .whatsNew,
                showsBadge: whatsNewStore.hasUnseenUpdates, fillsWidth: fillWidth
            ) {
                mainAreaContent = .whatsNew
            }
        }
        LaunchSidebarNavItem(label: "Settings", icon: "gearshape", fillsWidth: fillWidth) {
            onOpenSettings?()
        }
    }

    private var sidebarLogo: some View {
        HStack(spacing: 10) {
            Image("relay_icon_white copy")
                .resizable()
                .scaledToFit()
                .frame(width: 32, height: 32)
                .accessibilityHidden(true)
            Text("Relay")
                .font(.title3.weight(.semibold))
        }
    }

    /// The dashboard that opens at launch, with a button to stop that.
    private var startupFileChip: some View {
        HStack(spacing: 6) {
            Image(systemName: "pin.fill")
                .font(.caption2)
                .foregroundStyle(Color.accentColor)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text("Opens at launch")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                Text(startupFileName)
                    .font(.caption)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer(minLength: 0)
            Button {
                startupFileBookmarkData = Data()
                startupFileName = ""
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(.secondary)
                    .frame(minWidth: 28, minHeight: 28)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Don’t open a dashboard at launch")
            .accessibilityLabel("Stop opening \(startupFileName) at launch")
        }
        .padding(.leading, 8)
        .padding(.vertical, 2)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color.primary.opacity(0.06))
        )
    }

    // MARK: - Main area

    @ViewBuilder
    private var mainArea: some View {
        switch mainAreaContent {
        case .recent:
            if recentDocs.recentDocumentURLs.isEmpty {
                LaunchStartView(
                    onCreate: { size in onNewDashboard(size) },
                    onMoreSizes: { showingNewDashboardSheet = true },
                    onStartSetupWizard: onStartSetupWizard,
                    isNarrow: isNarrow
                )
                // The close button sits over the top-trailing corner.
                .padding(.trailing, saveState.hasRealDocument && !isNarrow ? Self.closeButtonReservedWidth : 0)
            } else {
                VStack(spacing: 0) {
                    recentToolbar
                    recentGrid
                }
            }
        case .whatsNew:
            WhatsNewFeedView(releases: whatsNewStore.visibleReleases)
        }
    }

    private var recentToolbar: some View {
        let layout = isNarrow
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 10))
            : AnyLayout(HStackLayout(spacing: 10))
        return layout {
            recentTitleAndSort
            filterField
        }
        .padding(.leading, isNarrow ? 16 : 24)
        .padding(.trailing, isNarrow ? 16 : 20)
        .padding(.top, 16)
        .padding(.bottom, 10)
        // Leave room on the trailing edge for the close button overlaid on top of
        // this row when it's showing -- otherwise it collides with the filter field.
        // In a narrow window the button is over the header instead.
        .padding(.trailing, saveState.hasRealDocument && !isNarrow ? Self.closeButtonReservedWidth : 0)
    }

    private var recentTitleAndSort: some View {
        HStack(spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text("Recent")
                    .font(.title3.weight(.bold))
                Text("\(recentDocs.recentDocumentURLs.count)")
                    .font(.subheadline)
                    .monospacedDigit()
                    .foregroundStyle(.tertiary)
                    .accessibilityLabel("\(recentDocs.recentDocumentURLs.count) dashboards")
            }

            Spacer()

            Menu {
                Picker("Sort", selection: $sortNewest) {
                    Text("Recently Opened").tag(true)
                    Text("Least Recently Opened").tag(false)
                }
                .pickerStyle(.inline)
                .labelsHidden()
            } label: {
                Text(sortNewest ? "Recently Opened" : "Least Recently Opened")
                    .font(.subheadline)
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .accessibilityLabel("Sort order")
        }
    }

    private var filterField: some View {
        HStack(spacing: 5) {
            Image(systemName: "magnifyingglass")
                .font(.caption)
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            TextField("Filter", text: $filterText)
                .textFieldStyle(.plain)
                .font(.subheadline)
                .accessibilityLabel("Filter recent dashboards")
            if !filterText.isEmpty {
                Button {
                    filterText = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.tertiary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear filter")
            }
        }
        .padding(.horizontal, 8)
        .frame(maxWidth: isNarrow ? .infinity : 168)
        .frame(height: 26)
        .background(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(Color.primary.opacity(0.06))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.10), lineWidth: 1)
        )
    }

    private var recentGrid: some View {
        ScrollView {
            if filteredRecentURLs.isEmpty {
                VStack(spacing: 10) {
                    Text("No dashboards match “\(filterText)”")
                        .foregroundStyle(.secondary)
                    Button("Clear Filter") { filterText = "" }
                }
                .frame(maxWidth: .infinity)
                .padding(.top, 80)
            } else {
                VStack(alignment: .leading, spacing: 14) {
                    LazyVGrid(
                        columns: [GridItem(.adaptive(minimum: 160, maximum: 220), spacing: 16, alignment: .top)],
                        alignment: .leading,
                        spacing: 16
                    ) {
                        ForEach(filteredRecentURLs, id: \.self) { url in
                            RecentFileCard(url: url, onTap: { onOpenRecent(url) })
                        }
                    }
#if os(macOS)
                    if startupFileName.isEmpty {
                        Text(DashboardPlatformCopy.startupFileHint)
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                    }
#endif
                }
                .padding(.horizontal, isNarrow ? 16 : 24)
                .padding(.top, 6)
                .padding(.bottom, 20)
            }
        }
    }

    private var filteredRecentURLs: [URL] {
        var urls = recentDocs.recentDocumentURLs
        if !sortNewest { urls = urls.reversed() }
        let query = filterText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return urls }
        return urls.filter {
            $0.deletingPathExtension().lastPathComponent
                .localizedCaseInsensitiveContains(query)
        }
    }
}

// MARK: - Sidebar helpers

private struct LaunchSidebarNavItem: View {
    let label: String
    let icon: String
    var isActive: Bool = false
    var showsBadge: Bool = false
    var isMuted: Bool = false
    /// Off in the narrow header, where the items sit side by side.
    var fillsWidth: Bool = true
    var action: (() -> Void)? = nil

    @State private var isHovered = false

    var body: some View {
        Button {
            action?()
        } label: {
            HStack(spacing: 6) {
                Label(label, systemImage: icon)
                    .foregroundStyle(isMuted ? .secondary : .primary)
                if showsBadge {
                    Circle()
                        .fill(Color.red)
                        .frame(width: 6, height: 6)
                        .accessibilityLabel("New updates")
                }
            }
            .frame(maxWidth: fillsWidth ? .infinity : nil, minHeight: 28, alignment: .leading)
            .padding(.horizontal, 8)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(Color.primary.opacity(isActive ? 0.08 : (isHovered ? 0.04 : 0)))
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.horizontal, fillsWidth ? 12 : 0)
        .onHover { isHovered = $0 }
        .accessibilityAddTraits(isActive ? .isSelected : [])
    }
}

/// The sidebar's two actions. Primary is the one filled control on Home (U14); both
/// press with a small scale that Reduce Motion turns into an opacity change (M6, M13).
private struct LaunchSidebarButtonStyle: ButtonStyle {
    enum Prominence { case primary, secondary }
    let prominence: Prominence

    func makeBody(configuration: Configuration) -> some View {
        StyledBody(configuration: configuration, prominence: prominence)
    }

    private struct StyledBody: View {
        let configuration: ButtonStyleConfiguration
        let prominence: Prominence
        @Environment(\.accessibilityReduceMotion) private var reduceMotion
        @State private var isHovered = false

        var body: some View {
            let isPrimary = prominence == .primary
            configuration.label
                .font(.subheadline.weight(isPrimary ? .semibold : .regular))
                .foregroundStyle(isPrimary ? Color.white : Color.primary)
                .padding(.horizontal, 12)
                .frame(minHeight: 32)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(isPrimary
                              ? Color.accentColor.opacity(isHovered ? 0.9 : 1)
                              : Color.primary.opacity(isHovered ? 0.12 : 0.08))
                )
                .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .scaleEffect(configuration.isPressed && !reduceMotion ? 0.97 : 1)
                .opacity(configuration.isPressed && reduceMotion ? 0.75 : 1)
                .animation(.easeOut(duration: 0.15), value: configuration.isPressed)
                .onHover { isHovered = $0 }
        }
    }
}

// MARK: - File metadata

private struct TileLayout {
    var offsetX: Double
    var offsetY: Double
    var width: Double
    var height: Double
}

private struct RelayFileMetadata {
    var tabCount: Int = 0
    var canvasWidth: Double = 1920
    var canvasHeight: Double = 1080
    var tiles: [TileLayout] = []
    var modified: Date?
}

// MARK: - Recent file card

private struct RecentFileCard: View {
    let url: URL
    let onTap: () -> Void

    @AppStorage("relay_startup_file_name") private var startupFileName: String = ""
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovered = false
    @State private var isLoading = false
    @State private var cachedThumbnail: Image? = nil
    @State private var metadata: RelayFileMetadata? = nil

    private static let outerRadius: CGFloat = 12
    private static let inset: CGFloat = 6

    private var fileName: String {
        url.deletingPathExtension().lastPathComponent
    }

    private var isPinned: Bool {
        !startupFileName.isEmpty && startupFileName == fileName
    }

    private var detailLine: String {
        var parts: [String] = []
        if let modified = metadata?.modified {
            parts.append("Edited " + RelativeDateTimeFormatter().localizedString(for: modified, relativeTo: Date()))
        }
        if let count = metadata?.tabCount, count > 0 {
            parts.append("\(count) tab\(count == 1 ? "" : "s")")
        }
        return parts.joined(separator: " · ")
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Self.outerRadius, style: .continuous)
        Button {
            isLoading = true
            onTap()
        } label: {
            VStack(alignment: .leading, spacing: 8) {
                thumbnailArea
                infoArea
            }
            .padding(Self.inset)
            .padding(.bottom, 4)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(shape.fill(Color.primary.opacity(isHovered ? 0.07 : 0.045)))
            // Alpha ring for the edge (S2); hover lifts with a shadow, not an accent border (S6).
            .overlay(shape.strokeBorder(Color.primary.opacity(isHovered ? 0.16 : 0.08), lineWidth: 1))
            .shadow(color: .black.opacity(isHovered ? 0.22 : 0), radius: 10, y: 4)
            .contentShape(shape)
        }
        .buttonStyle(RecentCardPressStyle(reduceMotion: reduceMotion))
        .animation(.easeOut(duration: 0.15), value: isHovered)
        .onHover { isHovered = $0 }
        .accessibilityLabel(fileName)
        .accessibilityValue(detailLine)
        .accessibilityHint(isPinned ? "Opens at launch" : "")
        .task(id: url) {
            // Load thumbnail from app cache (~/Library/Caches/Relay/thumbnails/)
            if let thumbURL = DashboardRootView.thumbnailCacheURL(for: url),
               FileManager.default.fileExists(atPath: thumbURL.path),
               let data = try? Data(contentsOf: thumbURL) {
                #if os(macOS)
                if let nsImage = NSImage(data: data) {
                    cachedThumbnail = Image(nsImage: nsImage)
                }
                #else
                if let uiImage = UIImage(data: data) {
                    cachedThumbnail = Image(uiImage: uiImage)
                }
                #endif
            }
            metadata = await loadMetadata(for: url)
        }
        .contextMenu {
            Button("Open") { onTap() }
            #if os(macOS)
            // Startup files rely on a security-scoped bookmark, which is macOS-only.
            Divider()
            if isPinned {
                Button("Don’t Open at Launch") {
                    UserDefaults.standard.removeObject(forKey: "relay_startup_file_bookmark")
                    UserDefaults.standard.removeObject(forKey: "relay_startup_file_name")
                }
            } else {
                Button("Open at Launch") {
                    if let data = try? url.bookmarkData(
                        options: .withSecurityScope,
                        includingResourceValuesForKeys: nil,
                        relativeTo: nil
                    ) {
                        UserDefaults.standard.set(data, forKey: "relay_startup_file_bookmark")
                        UserDefaults.standard.set(
                            url.deletingPathExtension().lastPathComponent,
                            forKey: "relay_startup_file_name"
                        )
                    }
                }
            }
            #endif
        }
    }

    @ViewBuilder
    private var thumbnailArea: some View {
        // Concentric with the card: outer radius minus the inset (S1).
        let shape = RoundedRectangle(cornerRadius: Self.outerRadius - Self.inset, style: .continuous)
        ZStack(alignment: .topLeading) {
            Color.primary.opacity(0.05)
            if let thumb = cachedThumbnail {
                thumb
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .allowsHitTesting(false)
            } else if let meta = metadata {
                // No saved thumbnail yet: draw the canvas and its tiles to scale from the file.
                RecentFileSchematic(metadata: meta)
                    .padding(10)
            }

            if isPinned {
                Label("Opens at Launch", systemImage: "pin.fill")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
                    .background(Capsule().fill(Color.accentColor))
                    .padding(6)
            }

            if isLoading {
                Color.black.opacity(0.35)
                ProgressView()
                    .progressViewStyle(.circular)
                    .tint(.white)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: 104)
        .clipShape(shape)
        // Image outline (S7): pure black/white at low alpha, inset so layout doesn't move.
        .overlay(shape.strokeBorder(Color.primary.opacity(0.10), lineWidth: 1))
    }

    private var infoArea: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(fileName)
                .font(.subheadline.weight(.semibold))
                .lineLimit(1)
                .truncationMode(.middle)
                .foregroundStyle(.primary)
            Text(detailLine.isEmpty ? " " : detailLine)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .padding(.horizontal, 4)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct RecentCardPressStyle: ButtonStyle {
    let reduceMotion: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.98 : 1)
            .opacity(configuration.isPressed && reduceMotion ? 0.8 : 1)
            .animation(.easeOut(duration: 0.15), value: configuration.isPressed)
    }
}

/// The selected tab's tiles drawn to scale inside the canvas outline.
private struct RecentFileSchematic: View {
    let metadata: RelayFileMetadata

    var body: some View {
        GeometryReader { proxy in
            let canvas = CGSize(width: max(metadata.canvasWidth, 1), height: max(metadata.canvasHeight, 1))
            let scale = min(proxy.size.width / canvas.width, proxy.size.height / canvas.height)
            let fitted = CGSize(width: canvas.width * scale, height: canvas.height * scale)
            ZStack(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: 3, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.22), lineWidth: 1)
                ForEach(Array(metadata.tiles.enumerated()), id: \.offset) { _, tile in
                    RoundedRectangle(cornerRadius: 2, style: .continuous)
                        .fill(Color.primary.opacity(0.14))
                        .frame(width: max(tile.width * scale, 2), height: max(tile.height * scale, 2))
                        .offset(x: tile.offsetX * scale, y: tile.offsetY * scale)
                }
                if metadata.tiles.isEmpty {
                    Text("\(Int(canvas.width)) × \(Int(canvas.height))")
                        .font(.caption2)
                        .monospacedDigit()
                        .foregroundStyle(.tertiary)
                        .frame(width: fitted.width, height: fitted.height)
                }
            }
            .frame(width: fitted.width, height: fitted.height)
            .clipped()
            .frame(width: proxy.size.width, height: proxy.size.height)
        }
        .accessibilityHidden(true)
    }
}

// MARK: - Async helpers

private func loadMetadata(for url: URL) async -> RelayFileMetadata? {
    return await Task.detached(priority: .utility) { () -> RelayFileMetadata? in
        let modified = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date
        guard let data = try? Data(contentsOf: url),
              let payload = try? JSONDecoder().decode(DashboardDocument.Payload.self, from: data)
        else {
            return modified.map { RelayFileMetadata(modified: $0) }
        }

        let defaultTileW = 260.0
        let defaultTileH = 200.0

        // Use the selected tab's tiles (or first tab) for the layout schematic
        let tabIdx = max(0, min(payload.selectedTabIndex, payload.tabs.count - 1))
        let canvas = (payload.tabs.isEmpty ? nil : payload.tabs[tabIdx].canvasSize)
            ?? payload.canvasSize
            ?? CGSize(width: 1920, height: 1080)
        let canvasW = Double(canvas.width)
        let canvasH = Double(canvas.height)
        let tiles: [TileLayout] = payload.tabs.isEmpty ? [] : payload.tabs[tabIdx].tiles.map { tile in
            TileLayout(
                offsetX: Double(tile.offset.width),
                offsetY: Double(tile.offset.height),
                width: tile.size.map { Double($0.width) } ?? defaultTileW,
                height: tile.size.map { Double($0.height) } ?? defaultTileH
            )
        }

        return RelayFileMetadata(
            tabCount: payload.tabs.count,
            canvasWidth: canvasW,
            canvasHeight: canvasH,
            tiles: tiles,
            modified: modified
        )
    }.value
}
