//
//  LessonClipPlayer.swift
//  Relay
//
//  Plays a Learn Relay clip as a silent loop, with its poster frame shown first.
//

import SwiftUI
import AVFoundation
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// A lesson clip in a box that keeps its 16:10 shape whether or not the movie has loaded
/// (ui-rules R5). The poster shows first and cross-fades to the movie once it can draw.
/// With Reduce Motion on, the clip waits for Play instead of starting on its own (M13).
struct LessonClipPlayer: View {
    let lesson: LearnLesson
    /// Called once the clip has played through one loop.
    var onFinishedLoop: () -> Void = {}

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var model = LessonClipModel()

    static let aspectRatio: CGFloat = 16.0 / 10.0
    private let cornerRadius: CGFloat = 10

    var body: some View {
        ZStack {
            Color.black

            if let poster = model.poster {
                poster
                    .resizable()
                    .scaledToFit()
                    .accessibilityHidden(true)
            }

            if model.hasClip {
                LessonClipSurface(player: model.player, isReadyForDisplay: $model.isReadyForDisplay)
                    .opacity(model.showsVideo ? 1 : 0)
                    .animation(.easeOut(duration: 0.2), value: model.showsVideo)
                    .accessibilityHidden(true)
            }

            if !model.hasClip && model.poster == nil {
                missingClipState
            }
        }
        .aspectRatio(Self.aspectRatio, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        // S7: a neutral 1px inset edge so the dark clip doesn't bleed into the dark sheet.
        .overlay(
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .strokeBorder(Color.white.opacity(0.1), lineWidth: 1)
        )
        .overlay(alignment: .bottomTrailing) {
            if model.hasClip {
                playPauseButton
                    .padding(10)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(lesson.clipDescription)
        .onAppear { load() }
        .onChange(of: lesson.id) { _, _ in load() }
        .onChange(of: reduceMotion) { _, reduce in
            if reduce { model.pause() }
        }
        .onDisappear { model.stop() }
    }

    private func load() {
        model.load(lesson: lesson, autoplay: !reduceMotion, onFinishedLoop: onFinishedLoop)
    }

    private var playPauseButton: some View {
        Button {
            model.isPlaying ? model.pause() : model.play()
        } label: {
            Image(systemName: model.isPlaying ? "pause.fill" : "play.fill")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.white)
                .contentTransition(.symbolEffect(.replace))
                .frame(width: 30, height: 30)
                .background(.black.opacity(0.55), in: Circle())
                .overlay(Circle().strokeBorder(Color.white.opacity(0.18), lineWidth: 1))
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(model.isPlaying ? "Pause" : "Play")
        .accessibilityLabel(model.isPlaying ? "Pause clip" : "Play clip")
    }

    private var missingClipState: some View {
        VStack(spacing: 8) {
            Image(systemName: "film")
                .font(.system(size: 26, weight: .regular))
                .foregroundStyle(.tertiary)
            Text("No recording for this lesson yet")
                .font(.callout)
                .foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Model

@MainActor
@Observable
final class LessonClipModel {
    let player = AVQueuePlayer()
    var poster: Image?
    var hasClip = false
    var isPlaying = false
    var isReadyForDisplay = false

    var showsVideo: Bool { hasClip && isReadyForDisplay && (isPlaying || hasStartedPlaying) }

    @ObservationIgnored private var looper: AVPlayerLooper?
    @ObservationIgnored private var loopObservation: NSKeyValueObservation?
    @ObservationIgnored private var loadedLessonID: String?
    @ObservationIgnored private var reportedLoop = false
    @ObservationIgnored private var onFinishedLoop: (() -> Void)?
    private var hasStartedPlaying = false

    init() {
        player.isMuted = true
        player.preventsDisplaySleepDuringVideoPlayback = false
    }

    func load(lesson: LearnLesson, autoplay: Bool, onFinishedLoop: @escaping () -> Void) {
        guard loadedLessonID != lesson.id else {
            if autoplay, hasClip, !isPlaying { play() }
            return
        }
        stop()
        loadedLessonID = lesson.id
        reportedLoop = false
        self.onFinishedLoop = onFinishedLoop
        hasStartedPlaying = false
        isReadyForDisplay = false
        poster = Self.posterImage(named: lesson.posterResourceName)

        guard let url = Bundle.main.url(forResource: lesson.clipResourceName, withExtension: "mp4") else {
            hasClip = false
            return
        }
        hasClip = true
        let item = AVPlayerItem(url: url)
        looper = AVPlayerLooper(player: player, templateItem: item)
        loopObservation = looper?.observe(\.loopCount, options: [.new]) { [weak self] looper, _ in
            guard looper.loopCount >= 1, let self else { return }
            Task { @MainActor in self.reportFirstLoop() }
        }
        if autoplay { play() }
    }

    private func reportFirstLoop() {
        guard !reportedLoop else { return }
        reportedLoop = true
        onFinishedLoop?()
    }

    func play() {
        guard hasClip else { return }
        player.play()
        isPlaying = true
        hasStartedPlaying = true
    }

    func pause() {
        player.pause()
        isPlaying = false
    }

    func stop() {
        player.pause()
        loopObservation?.invalidate()
        loopObservation = nil
        looper?.disableLooping()
        looper = nil
        player.removeAllItems()
        isPlaying = false
        loadedLessonID = nil
    }

    private static func posterImage(named name: String) -> Image? {
        guard let url = Bundle.main.url(forResource: name, withExtension: "jpg") else { return nil }
#if os(macOS)
        guard let image = NSImage(contentsOf: url) else { return nil }
        return Image(nsImage: image)
#else
        guard let image = UIImage(contentsOfFile: url.path) else { return nil }
        return Image(uiImage: image)
#endif
    }
}

// MARK: - Video surface

/// An `AVPlayerLayer` without transport controls (the clip is a silent illustration, not media
/// to scrub), reporting when it has a frame to show.
#if os(macOS)
private struct LessonClipSurface: NSViewRepresentable {
    let player: AVPlayer
    @Binding var isReadyForDisplay: Bool

    func makeNSView(context: Context) -> PlayerLayerView {
        let view = PlayerLayerView()
        view.playerLayer.player = player
        view.onReadyChange = { ready in isReadyForDisplay = ready }
        return view
    }

    func updateNSView(_ view: PlayerLayerView, context: Context) {
        if view.playerLayer.player !== player { view.playerLayer.player = player }
    }

    final class PlayerLayerView: NSView {
        let playerLayer = AVPlayerLayer()
        var onReadyChange: ((Bool) -> Void)?
        private var observation: NSKeyValueObservation?

        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
            layer = CALayer()
            playerLayer.videoGravity = .resizeAspect
            layer?.addSublayer(playerLayer)
            observation = playerLayer.observe(\.isReadyForDisplay, options: [.initial, .new]) { [weak self] layer, _ in
                let ready = layer.isReadyForDisplay
                DispatchQueue.main.async { self?.onReadyChange?(ready) }
            }
        }

        required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

        override func layout() {
            super.layout()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            playerLayer.frame = bounds
            CATransaction.commit()
        }
    }
}
#else
private struct LessonClipSurface: UIViewRepresentable {
    let player: AVPlayer
    @Binding var isReadyForDisplay: Bool

    func makeUIView(context: Context) -> PlayerLayerView {
        let view = PlayerLayerView()
        view.playerLayer.player = player
        view.onReadyChange = { ready in isReadyForDisplay = ready }
        return view
    }

    func updateUIView(_ view: PlayerLayerView, context: Context) {
        if view.playerLayer.player !== player { view.playerLayer.player = player }
    }

    final class PlayerLayerView: UIView {
        override static var layerClass: AnyClass { AVPlayerLayer.self }
        var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
        var onReadyChange: ((Bool) -> Void)?
        private var observation: NSKeyValueObservation?

        override init(frame: CGRect) {
            super.init(frame: frame)
            backgroundColor = .clear
            playerLayer.videoGravity = .resizeAspect
            observation = playerLayer.observe(\.isReadyForDisplay, options: [.initial, .new]) { [weak self] layer, _ in
                let ready = layer.isReadyForDisplay
                DispatchQueue.main.async { self?.onReadyChange?(ready) }
            }
        }

        required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }
    }
}
#endif
