//
//  WebpageModule.swift
//  Relay
//
//  Created by Codex on 4/17/26.
//

import SwiftUI
import WebKit

#if os(macOS)
import AppKit
#else
import UIKit
#endif

struct WebpageModuleView: View {
    @Environment(\.dashboardIsLANSnapshotRendering) private var isLANSnapshotRendering
    @Environment(\.dashboardIsWebpageViewportBypassActive) private var isWebpageViewportBypassActive
    @Environment(\.dashboardSetWebpageViewportBypass) private var setWebpageViewportBypass
    @Binding var model: WebpageModuleModel
    let isLiveMode: Bool

    var body: some View {
        let interactionEnabled = !isLiveMode || model.allowInteractionInLiveMode

        VStack(spacing: 0) {
            if !isLiveMode && !isLANSnapshotRendering {
                WebpageModuleToolbar(
                    model: $model,
                    webInteractionModeEnabled: isWebpageViewportBypassActive
                )
            }

            Group {
                if model.trimmedURLString.isEmpty {
                    WebpageModulePlaceholder(
                        systemImage: "globe",
                        title: "No webpage URL",
                        message: "Open module settings and add a URL."
                    )
                } else if model.normalizedURL == nil {
                    WebpageModulePlaceholder(
                        systemImage: "exclamationmark.triangle",
                        title: "Invalid URL",
                        message: "Use an http or https webpage address."
                    )
                } else if isLANSnapshotRendering {
                    WebpageSnapshotFallback(model: model)
                } else {
                    WebpageWebViewContainer(
                        model: $model,
                        showsToolbar: !isLiveMode,
                        interactionEnabled: interactionEnabled,
                        webInteractionModeEnabled: isWebpageViewportBypassActive
                    )
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onDisappear {
            if isWebpageViewportBypassActive {
                setWebpageViewportBypass(model.id, false)
            }
        }
    }
}

/// The last picture of each webpage tile shown on this computer. The pictures other computers
/// see of a tab are drawn off screen, where a page can't load, so they show this (finding M5).
@MainActor
final class WebpageMirrorPictures {
    static let shared = WebpageMirrorPictures()
    private var pictures: [UUID: CGImage] = [:]

    func picture(for moduleID: UUID) -> CGImage? { pictures[moduleID] }

    func set(_ picture: CGImage?, for moduleID: UUID) {
        pictures[moduleID] = picture
    }
}

private struct WebpageSnapshotFallback: View {
    let model: WebpageModuleModel

    var body: some View {
        if let picture = WebpageMirrorPictures.shared.picture(for: model.id) {
            Image(decorative: picture, scale: 1, orientation: .up)
                .resizable()
                .scaledToFill()
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                .clipped()
        } else {
            placeholder
        }
    }

    private var placeholder: some View {
        VStack(spacing: 10) {
            Image(systemName: "globe")
                .font(.system(size: 28, weight: .semibold))
                .foregroundStyle(.secondary)
            Text(snapshotTitle)
                .font(.headline)
                .lineLimit(2)
                .multilineTextAlignment(.center)
            Text(snapshotSubtitle)
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            if let url = model.normalizedURL {
                Text(url.absoluteString)
                    .font(.caption2.monospaced())
                    .foregroundStyle(.secondary)
                    .lineLimit(3)
                    .multilineTextAlignment(.center)
                    .padding(.top, 2)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var snapshotTitle: String {
        if let url = model.normalizedURL {
            return url.host(percentEncoded: false) ?? "Webpage"
        }
        return "Webpage"
    }

    private var snapshotSubtitle: String {
        "The page shows here once it has opened on this computer."
    }
}

private struct WebpageModuleToolbar: View {
    @Environment(\.dashboardSetWebpageViewportBypass) private var setWebpageViewportBypass
    @Binding var model: WebpageModuleModel
    let webInteractionModeEnabled: Bool

    @State private var canGoBack = false
    @State private var canGoForward = false

    #if os(iOS)
    private let hitTarget: CGFloat = 44
    #else
    private let hitTarget: CGFloat = 30
    #endif

    /// Icon-only label whose whole square is tappable, not just the glyph.
    private func toolbarLabel(_ title: String, systemImage: String) -> some View {
        Label(title, systemImage: systemImage)
            .labelStyle(.iconOnly)
            .frame(width: hitTarget, height: hitTarget)
            .contentShape(.rect)
    }

    var body: some View {
        HStack(spacing: 10) {
            Button {
                NotificationCenter.default.post(name: .webpageModuleGoBack, object: model.id)
            } label: {
                toolbarLabel("Back", systemImage: "chevron.backward")
            }
            .buttonStyle(.plain)
            .help("Back")
            .disabled(!canGoBack)

            Button {
                NotificationCenter.default.post(name: .webpageModuleGoForward, object: model.id)
            } label: {
                toolbarLabel("Forward", systemImage: "chevron.forward")
            }
            .buttonStyle(.plain)
            .help("Forward")
            .disabled(!canGoForward)

            Button {
                NotificationCenter.default.post(name: .webpageModuleReload, object: model.id)
            } label: {
                toolbarLabel("Reload", systemImage: "arrow.clockwise")
            }
            .buttonStyle(.plain)
            .help("Reload")

            Button {
                setWebpageViewportBypass(model.id, !webInteractionModeEnabled)
            } label: {
                toolbarLabel(
                    "Webpage Gesture Mode",
                    systemImage: webInteractionModeEnabled ? "hand.draw.fill" : "hand.draw"
                )
                .foregroundStyle(webInteractionModeEnabled ? Color.red : .primary)
                .background(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(webInteractionModeEnabled ? Color.red.opacity(0.16) : Color.clear)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .stroke(webInteractionModeEnabled ? Color.red.opacity(0.45) : Color.clear, lineWidth: 1)
                )
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(webInteractionModeEnabled ? .isSelected : [])
            .help(
                webInteractionModeEnabled
                    ? "Disable webpage gesture mode"
                    : "Enable webpage gesture mode so scroll, pinch, and trackpad gestures stay inside the webpage"
            )

            Spacer(minLength: 0)

            Button {
                guard let url = model.normalizedURL else { return }
                #if os(macOS)
                NSWorkspace.shared.open(url)
                #else
                UIApplication.shared.open(url)
                #endif
            } label: {
                toolbarLabel("Open in Browser", systemImage: "safari")
            }
            .buttonStyle(.plain)
            .help("Open in Browser")
            .disabled(model.normalizedURL == nil)
        }
        .font(.system(size: 15, weight: .semibold))
        .padding(.horizontal, 12)
        // Same overall bar height as before; iPad's taller targets take up the padding.
        .padding(.vertical, hitTarget > 30 ? 3 : 10)
        .background(Color.white.opacity(0.06))
        .onReceive(NotificationCenter.default.publisher(for: .webpageModuleNavigationStateChanged)) { note in
            guard let payload = note.object as? WebpageNavigationState,
                  payload.moduleID == model.id else {
                return
            }
            canGoBack = payload.canGoBack
            canGoForward = payload.canGoForward
        }
    }
}

private struct WebpageModulePlaceholder: View {
    let systemImage: String
    let title: String
    let message: String

    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: systemImage)
                .font(.system(size: 28, weight: .semibold))
                .foregroundStyle(.secondary)
            Text(title)
                .font(.headline)
            Text(message)
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct WebpageModuleSettingsView: View {
    @Binding var model: WebpageModuleModel
    let onPersist: () -> Void

    @StateObject private var favoritesStore = WebpageFavoritesStore.shared
    @State private var favoritesExpanded = false
    @State private var urlInput: String = ""
    @FocusState private var urlFieldFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ModuleSettingsSection("Page") {
                HStack(spacing: 8) {
                    // Commits on Return or focus loss, not per keystroke: every commit
                    // reloads the page.
                    TextField("https://example.com", text: $urlInput)
                        .textFieldStyle(.roundedBorder)
                        .focused($urlFieldFocused)
                        .autocorrectionDisabled()
                        #if os(iOS)
                        .textInputAutocapitalization(.never)
                        .keyboardType(.URL)
                        #endif
                        .onSubmit { commitURLInput() }
                        .onAppear {
                            urlInput = model.urlString
                        }
                        .onDisappear { commitURLInput() }
                        .onChange(of: urlFieldFocused) { _, focused in
                            if !focused { commitURLInput() }
                        }
                        .onChange(of: model.urlString, initial: false) { _, newValue in
                            if urlInput != newValue && !urlFieldFocused {
                                urlInput = newValue
                            }
                        }

                    Button {
                        toggleCurrentFavorite()
                    } label: {
                        Image(systemName: currentURLIsFavorite ? "star.fill" : "star")
                    }
                    .buttonStyle(.borderless)
                    .help(currentURLIsFavorite ? "Remove URL from favorites" : "Save URL as favorite")
                    .disabled(model.normalizedURL == nil)
                }

                if !model.trimmedURLString.isEmpty && model.normalizedURL == nil {
                    Text("Enter a valid http or https URL.")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }

                DisclosureGroup(isExpanded: $favoritesExpanded) {
                    if favoritesStore.favorites.isEmpty {
                        Text("No saved favorites")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .padding(.top, 4)
                    } else {
                        VStack(alignment: .leading, spacing: 8) {
                            ForEach(favoritesStore.favorites) { favorite in
                                HStack(spacing: 8) {
                                    Button {
                                        applyFavorite(favorite)
                                    } label: {
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(favorite.title)
                                                .foregroundStyle(.primary)
                                            Text(favorite.trimmedURLString)
                                                .font(.caption2)
                                                .foregroundStyle(.secondary)
                                                .lineLimit(1)
                                        }
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                    }
                                    .buttonStyle(.plain)

                                    Button(role: .destructive) {
                                        favoritesStore.removeFavorite(id: favorite.id)
                                    } label: {
                                        Image(systemName: "trash")
                                    }
                                    .buttonStyle(.borderless)
                                    .accessibilityLabel("Remove favorite")
                                }
                            }
                        }
                        .padding(.top, 4)
                    }
                } label: {
                    Label("Favorites", systemImage: "star")
                }
            }

            ModuleSettingsSection("Refresh") {
                Toggle(
                    "Auto-refresh",
                    isOn: Binding(
                        get: { model.effectiveRefreshIntervalSeconds != nil },
                        set: { isEnabled in
                            model.refreshIntervalSeconds = isEnabled
                                ? max(model.clampedRefreshIntervalSeconds, 60)
                                : 0
                            onPersist()
                        }
                    )
                )

                if model.effectiveRefreshIntervalSeconds != nil {
                    ModuleSettingsDurationRow(
                        "Refresh every",
                        seconds: Binding(
                            get: { Int(refreshBinding.wrappedValue) },
                            set: { refreshBinding.wrappedValue = Double($0) }
                        ),
                        in: 15...3600,
                        step: 15
                    )
                }
            }

            ModuleSettingsSection(
                "Behavior",
                footnote: "Back, forward, reload, and open externally are available only while editing the module."
            ) {
                ModuleSettingsRow("Session") {
                    Picker("Session", selection: Binding(
                        get: { model.sessionMode },
                        set: { newValue in
                            model.sessionMode = newValue
                            onPersist()
                        }
                    )) {
                        ForEach(WebpageModuleModel.SessionMode.allCases) { mode in
                            Text(mode.title).tag(mode)
                        }
                    }
                    .pickerStyle(.menu)
                    .labelsHidden()
                    .fixedSize()
                }

                ModuleSettingsRow("Render mode") {
                    Picker("Render mode", selection: Binding(
                        get: { model.renderMode },
                        set: { newValue in
                            model.renderMode = newValue
                            onPersist()
                        }
                    )) {
                        ForEach(WebpageModuleModel.RenderMode.allCases) { mode in
                            Text(mode.title).tag(mode)
                        }
                    }
                    .pickerStyle(.menu)
                    .labelsHidden()
                    .fixedSize()
                }

                Toggle("Allow interaction in Live Mode", isOn: Binding(
                    get: { model.allowInteractionInLiveMode },
                    set: { newValue in
                        model.allowInteractionInLiveMode = newValue
                        onPersist()
                    }
                ))

                if model.sessionMode == .rememberLogin {
                    Button("Clear saved website session") {
                        WebpageSessionStore.clearPersistentSession(for: model.id)
                        NotificationCenter.default.post(name: .webpageModuleResetSession, object: model.id)
                    }
                    .buttonStyle(.borderless)
                }
            }
        }
    }

    private var refreshBinding: Binding<Double> {
        Binding(
            get: { model.clampedRefreshIntervalSeconds },
            set: { newValue in
                model.refreshIntervalSeconds = min(max(newValue, 15), 3600)
                onPersist()
            }
        )
    }

    private var currentURLIsFavorite: Bool {
        favoritesStore.contains(urlString: model.trimmedURLString)
    }

    private func commitURLInput() {
        guard urlInput != model.urlString else { return }
        model.urlString = urlInput
        onPersist()
    }

    private func toggleCurrentFavorite() {
        guard let url = model.normalizedURL else { return }

        if currentURLIsFavorite {
            favoritesStore.removeFavorite(urlString: url.absoluteString)
            return
        }

        favoritesStore.addFavorite(
            title: url.host(percentEncoded: false) ?? "",
            urlString: url.absoluteString
        )
    }

    private func applyFavorite(_ favorite: WebpageFavorite) {
        urlInput = favorite.trimmedURLString
        model.urlString = favorite.trimmedURLString
        onPersist()
    }
}

private struct WebpageWebViewContainer: View {
    @Binding var model: WebpageModuleModel
    let showsToolbar: Bool
    let interactionEnabled: Bool
    let webInteractionModeEnabled: Bool

    @State private var revision: Int = 0
    @State private var isLoading = false
    @State private var hasFinishedLoad = false
    @State private var loadErrorMessage: String?

    var body: some View {
        let viewID = "\(model.id.uuidString)-\(revision)-\(model.sessionMode.rawValue)"

        webView(viewID: viewID)
            .overlay(alignment: .topTrailing) {
                // In Live Mode only the first load shows a spinner, so auto-refresh
                // doesn't flash one on a live screen.
                if isLoading && (showsToolbar || !hasFinishedLoad) {
                    ProgressView()
                        .controlSize(.small)
                        .padding(6)
                        .background(.regularMaterial, in: Capsule())
                        .padding(8)
                        .accessibilityLabel("Loading webpage")
                        .transition(.opacity)
                }
            }
            .overlay(alignment: .bottom) {
                if let loadErrorMessage {
                    HStack(spacing: 8) {
                        Label {
                            Text("Couldn't load page: \(loadErrorMessage)")
                                .lineLimit(2)
                        } icon: {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .foregroundStyle(.orange)
                        }
                        .font(.caption)
                        Spacer(minLength: 4)
                        Button("Retry") {
                            NotificationCenter.default.post(name: .webpageModuleReload, object: model.id)
                        }
                        .controlSize(.small)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .padding(8)
                    .transition(.opacity)
                }
            }
            .animation(.spring(duration: 0.3, bounce: 0), value: isLoading)
            .animation(.spring(duration: 0.3, bounce: 0), value: loadErrorMessage)
            .onReceive(NotificationCenter.default.publisher(for: .webpageModuleNavigationStateChanged)) { note in
                guard let payload = note.object as? WebpageNavigationState,
                      payload.moduleID == model.id else {
                    return
                }
                isLoading = payload.isLoading
                loadErrorMessage = payload.errorMessage
                if !payload.isLoading && payload.errorMessage == nil && payload.hasContent {
                    hasFinishedLoad = true
                }
            }
    }

    private func webView(viewID: String) -> some View {
        WebpageWebViewRepresentable(
            moduleID: model.id,
            url: model.normalizedURL,
            refreshInterval: model.effectiveRefreshIntervalSeconds,
            sessionMode: model.sessionMode,
            contentMode: model.renderMode.preferredContentMode,
            interactionEnabled: interactionEnabled,
            scrollInputEnabled: interactionEnabled && (webInteractionModeEnabled || !showsToolbar),
            showsToolbar: showsToolbar,
            revision: revision
        )
        .id(viewID)
        .onChange(of: model.normalizedURL, initial: false) { _, _ in
            revision += 1
        }
        .onChange(of: model.sessionMode, initial: false) { _, _ in
            revision += 1
        }
        .onChange(of: model.renderMode, initial: false) { _, _ in
            revision += 1
        }
    }
}

#if os(macOS)
private struct WebpageWebViewRepresentable: NSViewRepresentable {
    let moduleID: UUID
    let url: URL?
    let refreshInterval: Double?
    let sessionMode: WebpageModuleModel.SessionMode
    let contentMode: WKWebpagePreferences.ContentMode
    let interactionEnabled: Bool
    let scrollInputEnabled: Bool
    let showsToolbar: Bool
    let revision: Int

    func makeCoordinator() -> Coordinator {
        Coordinator(moduleID: moduleID)
    }

    func makeNSView(context: Context) -> WKWebView {
        let view = WebpageModuleFactory.makeWebView(
            moduleID: moduleID,
            sessionMode: sessionMode,
            coordinator: context.coordinator
        )
        context.coordinator.attach(webView: view)
        return view
    }

    func updateNSView(_ nsView: WKWebView, context: Context) {
        context.coordinator.update(
            webView: nsView,
            url: url,
            refreshInterval: refreshInterval,
            sessionMode: sessionMode,
            contentMode: contentMode,
            interactionEnabled: interactionEnabled,
            scrollInputEnabled: scrollInputEnabled,
            showsToolbar: showsToolbar,
            revision: revision
        )
    }
}
#else
private struct WebpageWebViewRepresentable: UIViewRepresentable {
    let moduleID: UUID
    let url: URL?
    let refreshInterval: Double?
    let sessionMode: WebpageModuleModel.SessionMode
    let contentMode: WKWebpagePreferences.ContentMode
    let interactionEnabled: Bool
    let scrollInputEnabled: Bool
    let showsToolbar: Bool
    let revision: Int

    func makeCoordinator() -> Coordinator {
        Coordinator(moduleID: moduleID)
    }

    func makeUIView(context: Context) -> WKWebView {
        let view = WebpageModuleFactory.makeWebView(
            moduleID: moduleID,
            sessionMode: sessionMode,
            coordinator: context.coordinator
        )
        context.coordinator.attach(webView: view)
        return view
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {
        context.coordinator.update(
            webView: uiView,
            url: url,
            refreshInterval: refreshInterval,
            sessionMode: sessionMode,
            contentMode: contentMode,
            interactionEnabled: interactionEnabled,
            scrollInputEnabled: scrollInputEnabled,
            showsToolbar: showsToolbar,
            revision: revision
        )
    }
}
#endif

private enum WebpageModuleFactory {
    static func makeWebView(
        moduleID: UUID,
        sessionMode: WebpageModuleModel.SessionMode,
        coordinator: Coordinator
    ) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = WebpageSessionStore.dataStore(for: moduleID, sessionMode: sessionMode)
        configuration.defaultWebpagePreferences.preferredContentMode = .recommended
        configuration.mediaTypesRequiringUserActionForPlayback = .all
        configuration.allowsAirPlayForMediaPlayback = false
#if os(iOS)
        configuration.allowsPictureInPictureMediaPlayback = false
#endif
        let webView = CanvasFriendlyWKWebView(frame: .zero, configuration: configuration)
        webView.navigationDelegate = coordinator
        webView.uiDelegate = coordinator
        webView.allowsBackForwardNavigationGestures = false
        coordinator.registerNotifications()
        NotificationCenter.default.post(
            name: .webpageModuleNavigationStateChanged,
            object: WebpageNavigationState(
                moduleID: moduleID,
                canGoBack: false,
                canGoForward: false,
                isLoading: false,
                errorMessage: nil,
                hasContent: false
            )
        )
        return webView
    }
}

private final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate {
    private let moduleID: UUID
    private weak var webView: WKWebView?
    private var lastLoadedURL: URL?
    private var currentRevision: Int = -1
    private var timer: Timer?
    /// Keeps the picture other computers see of this page current.
    private var pictureTimer: Timer?
    private var configuredRefreshInterval: Double?
    private var notificationsRegistered = false
    /// Last navigation error shown on the tile; cleared when the next load starts.
    private var lastErrorMessage: String?

    init(moduleID: UUID) {
        self.moduleID = moduleID
    }

    func attach(webView: WKWebView) {
        self.webView = webView
        guard pictureTimer == nil else { return }
        pictureTimer = Timer.scheduledTimer(withTimeInterval: 15, repeats: true) { [weak self] timer in
            guard let self, self.webView != nil else { timer.invalidate(); return }
            MainActor.assumeIsolated { self.keepMirrorPicture() }
        }
    }

    /// A page that isn't on screen gives no picture: the last one stays.
    @MainActor
    private func keepMirrorPicture() {
        guard let webView, webView.window != nil, webView.bounds.width > 0, webView.bounds.height > 0,
              !webView.isLoading else { return }
        let moduleID = moduleID
        webView.takeSnapshot(with: nil) { image, _ in
            guard let image else { return }
#if os(macOS)
            let picture = image.cgImage(forProposedRect: nil, context: nil, hints: nil)
#else
            let picture = image.cgImage
#endif
            if let picture { WebpageMirrorPictures.shared.set(picture, for: moduleID) }
        }
    }

    func registerNotifications() {
        guard !notificationsRegistered else { return }
        notificationsRegistered = true
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(goBack), name: .webpageModuleGoBack, object: moduleID)
        center.addObserver(self, selector: #selector(goForward), name: .webpageModuleGoForward, object: moduleID)
        center.addObserver(self, selector: #selector(reloadPage), name: .webpageModuleReload, object: moduleID)
        center.addObserver(self, selector: #selector(resetSession), name: .webpageModuleResetSession, object: moduleID)
    }

    func update(
        webView: WKWebView,
        url: URL?,
        refreshInterval: Double?,
        sessionMode: WebpageModuleModel.SessionMode,
        contentMode: WKWebpagePreferences.ContentMode,
        interactionEnabled: Bool,
        scrollInputEnabled: Bool,
        showsToolbar: Bool,
        revision: Int
    ) {
        _ = sessionMode
        webView.configuration.defaultWebpagePreferences.preferredContentMode = contentMode
        applyInteraction(interactionEnabled, to: webView)
        applyScrollInput(scrollInputEnabled, to: webView)
        webView.allowsBackForwardNavigationGestures = showsToolbar

        if currentRevision != revision {
            currentRevision = revision
            lastLoadedURL = nil
            lastErrorMessage = nil
        }

        if let url, lastLoadedURL != url || webView.url == nil {
            lastLoadedURL = url
            webView.load(URLRequest(url: url))
        }

        configureRefresh(interval: refreshInterval, for: webView)
        publishNavigationState(for: webView)
    }

    private func configureRefresh(interval: Double?, for webView: WKWebView) {
        guard configuredRefreshInterval != interval else { return }

        configuredRefreshInterval = interval
        timer?.invalidate()
        timer = nil

        guard let interval else { return }

        timer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak webView] _ in
            guard let webView else { return }
            webView.reload()
        }
    }

    private func applyInteraction(_ enabled: Bool, to webView: WKWebView) {
#if os(iOS)
        webView.isUserInteractionEnabled = enabled
#else
        webView.enclosingScrollView?.hasHorizontalScroller = enabled
        webView.enclosingScrollView?.hasVerticalScroller = enabled
#endif
    }

    private func applyScrollInput(_ enabled: Bool, to webView: WKWebView) {
#if os(iOS)
        webView.scrollView.isScrollEnabled = enabled
#else
        (webView as? CanvasFriendlyWKWebView)?.scrollInputEnabled = enabled
#endif
    }

    private func publishNavigationState(for webView: WKWebView) {
        NotificationCenter.default.post(
            name: .webpageModuleNavigationStateChanged,
            object: WebpageNavigationState(
                moduleID: moduleID,
                canGoBack: webView.canGoBack,
                canGoForward: webView.canGoForward,
                isLoading: webView.isLoading,
                errorMessage: lastErrorMessage,
                hasContent: webView.url != nil
            )
        )
    }

    /// Cancelled navigations (a new load replacing one in flight) aren't failures.
    private static func isIgnorableNavigationError(_ error: Error) -> Bool {
        let nsError = error as NSError
        if nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled { return true }
        // WebKitErrorFrameLoadInterruptedByPolicyChange: e.g. a link we opened externally.
        if nsError.domain == "WebKitErrorDomain" && nsError.code == 102 { return true }
        return false
    }

    private func recordNavigationError(_ error: Error, for webView: WKWebView) {
        if !Self.isIgnorableNavigationError(error) {
            lastErrorMessage = error.localizedDescription
        }
        publishNavigationState(for: webView)
    }

    @objc private func goBack() {
        webView?.goBack()
    }

    @objc private func goForward() {
        webView?.goForward()
    }

    @objc private func reloadPage() {
        guard let webView else { return }
        // After a failed first load there is nothing to reload; load the URL again.
        if (webView.url == nil || lastErrorMessage != nil), let url = lastLoadedURL {
            webView.load(URLRequest(url: url))
        } else {
            webView.reload()
        }
    }

    @objc private func resetSession() {
        timer?.invalidate()
        if let webView {
            webView.stopLoading()
            webView.loadHTMLString("", baseURL: nil)
        }
        lastLoadedURL = nil
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        lastErrorMessage = nil
        publishNavigationState(for: webView)
        // A moment for the page to draw itself.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
            MainActor.assumeIsolated { self?.keepMirrorPicture() }
        }
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        lastErrorMessage = nil
        publishNavigationState(for: webView)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        recordNavigationError(error, for: webView)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        recordNavigationError(error, for: webView)
    }

    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction,
        decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
    ) {
        if navigationAction.targetFrame == nil, let url = navigationAction.request.url {
            #if os(macOS)
            NSWorkspace.shared.open(url)
            #else
            UIApplication.shared.open(url)
            #endif
            decisionHandler(.cancel)
            return
        }

        decisionHandler(.allow)
    }

    deinit {
        timer?.invalidate()
        pictureTimer?.invalidate()
        NotificationCenter.default.removeObserver(self)
    }
}

#if os(macOS)
private final class CanvasFriendlyWKWebView: WKWebView {
    var scrollInputEnabled: Bool = true

    override func scrollWheel(with event: NSEvent) {
        guard scrollInputEnabled else { return }
        super.scrollWheel(with: event)
    }

    override func magnify(with event: NSEvent) {
        guard scrollInputEnabled else { return }
        super.magnify(with: event)
    }
}
#else
private typealias CanvasFriendlyWKWebView = WKWebView
#endif

private struct WebpageNavigationState {
    let moduleID: UUID
    let canGoBack: Bool
    let canGoForward: Bool
    let isLoading: Bool
    let errorMessage: String?
    let hasContent: Bool
}

private enum WebpageSessionStore {
    static func dataStore(
        for moduleID: UUID,
        sessionMode: WebpageModuleModel.SessionMode
    ) -> WKWebsiteDataStore {
        switch sessionMode {
        case .privateSession:
            return .nonPersistent()
        case .rememberLogin:
            return WKWebsiteDataStore(forIdentifier: moduleID)
        }
    }

    static func clearPersistentSession(for moduleID: UUID) {
        let store = WKWebsiteDataStore(forIdentifier: moduleID)
        let dataTypes = WKWebsiteDataStore.allWebsiteDataTypes()
        store.fetchDataRecords(ofTypes: dataTypes) { records in
            store.removeData(ofTypes: dataTypes, for: records) { }
        }
    }
}

private extension Notification.Name {
    static let webpageModuleGoBack = Notification.Name("WebpageModuleGoBack")
    static let webpageModuleGoForward = Notification.Name("WebpageModuleGoForward")
    static let webpageModuleReload = Notification.Name("WebpageModuleReload")
    static let webpageModuleResetSession = Notification.Name("WebpageModuleResetSession")
    static let webpageModuleNavigationStateChanged = Notification.Name("WebpageModuleNavigationStateChanged")
}

enum WebpageModulePlugin: DashboardModulePlugin {
    static var kind: DashboardModuleKind { .webpage(WebpageModuleModel()) }

    static func tileView(
        tab: Binding<DashboardTab>,
        tile: Binding<DashboardTileModel>,
        module: Binding<DashboardModuleModel>,
        isLiveMode: Bool
    ) -> AnyView {
        let modelBinding = Binding<WebpageModuleModel>(
            get: {
                if case .webpage(let model) = module.wrappedValue.kind {
                    return model
                }
                return WebpageModuleModel()
            },
            set: { newValue in
                var updated = module.wrappedValue
                updated.kind = .webpage(newValue)
                module.wrappedValue = updated
            }
        )

        return AnyView(WebpageModuleView(model: modelBinding, isLiveMode: isLiveMode))
    }
}
