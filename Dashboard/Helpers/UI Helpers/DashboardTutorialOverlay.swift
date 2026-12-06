//
//  DashboardTutorialOverlay.swift
//  Relay
//
//  Created by David Bullard on 1/31/26.
//
//  "Show Me" from a Learn Relay lesson: dims the window, leaves one real control lit, and puts
//  a short caption beside it. The lessons themselves live in Dashboard/Learn.
//

import SwiftUI
import Combine

// MARK: - Anchors

/// Marks a view that Learn Relay can point at. Use a stable id (e.g. "root.liveMode").
struct TutorialAnchor: ViewModifier {
    let id: String
    @Environment(\.tutorialAnchorsEnabled) private var isEnabled

    func body(content: Content) -> some View {
        content
            .background {
                // Only measure while a spotlight is showing. Otherwise every anchor frame change
                // (each frame of the Canvas/Automation flip, canvas pans and zooms) re-merges the
                // preference and re-renders the hidden overlay.
                if isEnabled {
                    GeometryReader { proxy in
                        Color.clear
                            .preference(
                                key: TutorialAnchorPreferenceKey.self,
                                value: [id: proxy.frame(in: .named("tutorialRoot"))]
                            )
                    }
                }
            }
#if os(macOS) && DEBUG
            .background {
                // Learn Relay clip recording (DEBUG, capture launches only): report the frame in
                // this window's space too, so controls in sheets can be aimed at.
                if TutorialCaptureStage.shared.isActive {
                    GeometryReader { proxy in
                        Color.clear
                            .onChange(of: proxy.frame(in: .global), initial: true) { _, frame in
                                TutorialCaptureStage.shared.windowAnchors[id] = frame
                            }
                    }
                }
            }
#endif
    }
}

private struct TutorialAnchorsEnabledKey: EnvironmentKey {
    static let defaultValue: Bool = true
}

extension EnvironmentValues {
    /// Whether `.tutorialAnchor(_:)` reports frames. The dashboard root turns this on only while
    /// a spotlight is presented.
    var tutorialAnchorsEnabled: Bool {
        get { self[TutorialAnchorsEnabledKey.self] }
        set { self[TutorialAnchorsEnabledKey.self] = newValue }
    }
}

extension View {
    func tutorialAnchor(_ id: String) -> some View {
        modifier(TutorialAnchor(id: id))
    }
}

struct TutorialAnchorPreferenceKey: PreferenceKey {
    static var defaultValue: [String: CGRect] = [:]
    static func reduce(value: inout [String: CGRect], nextValue: () -> [String: CGRect]) {
        value.merge(nextValue(), uniquingKeysWith: { $1 })
    }
}

// MARK: - Controller

/// What a spotlight points at and says.
struct TutorialSpotlight: Equatable {
    let anchorID: String
    let title: String
    let message: String
    /// The lesson "Back to Lesson" returns to.
    let lessonID: String
}

/// Kept by `DashboardRootView` as a @StateObject.
final class DashboardTutorialController: ObservableObject {
    @Published var isPresented: Bool = false
    @Published private(set) var spotlight: TutorialSpotlight?

    func show(_ spotlight: TutorialSpotlight) {
        self.spotlight = spotlight
        isPresented = true
    }

    func stop() {
        isPresented = false
        spotlight = nil
    }

    /// Arrow keys while a spotlight shows: → (or Return) dismisses it, ← does nothing.
    func next() { stop() }
    func back() {}
}

// MARK: - Overlay

/// Dims the window except the spotlit control, and shows its caption beside it.
struct DashboardTutorialOverlay: View {
    @ObservedObject var controller: DashboardTutorialController
    let anchors: [String: CGRect]
    let onBackToLesson: (String) -> Void

    private let spotlightPadding: CGFloat = 6
    private let spotlightRadius: CGFloat = 12
    private let calloutWidth: CGFloat = 300
    private let calloutGap: CGFloat = 14
    private let margin: CGFloat = 16

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var ringPulse = false

    var body: some View {
        GeometryReader { proxy in
            if controller.isPresented, let spotlight = controller.spotlight {
                content(spotlight: spotlight, size: proxy.size)
                    .transition(.opacity)
            }
        }
        .allowsHitTesting(controller.isPresented)
        .accessibilityHidden(!controller.isPresented)
        .animation(.easeOut(duration: 0.2), value: controller.isPresented)
#if os(macOS)
        .onExitCommand {
            guard controller.isPresented else { return }
            controller.stop()
        }
#endif
        .onChange(of: controller.spotlight, initial: true) { _, spotlight in
            guard spotlight != nil else { ringPulse = false; return }
            playRingPulse()
        }
    }

    @ViewBuilder
    private func content(spotlight: TutorialSpotlight, size: CGSize) -> some View {
        let target = anchors[spotlight.anchorID]?.insetBy(dx: -spotlightPadding, dy: -spotlightPadding)

        ZStack(alignment: .topLeading) {
            // Scrim with a hole over the target, so the real control stays lit and readable.
            SpotlightScrim(hole: target, cornerRadius: spotlightRadius)
                .fill(Color.black.opacity(0.5), style: FillStyle(eoFill: true))
                .ignoresSafeArea()
                .contentShape(Rectangle())
                .onTapGesture { controller.stop() }
                .accessibilityHidden(true)

            if let target {
                RoundedRectangle(cornerRadius: spotlightRadius, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.85), lineWidth: 1.5)
                    .frame(width: target.width, height: target.height)
                    .offset(x: target.minX, y: target.minY)
                    .allowsHitTesting(false)

                // One expanding ring draws the eye to the target, twice, then stops (M3).
                RoundedRectangle(cornerRadius: spotlightRadius, style: .continuous)
                    .stroke(Color.white.opacity(ringPulse ? 0 : 0.6), lineWidth: 2)
                    .frame(width: target.width, height: target.height)
                    .scaleEffect(ringPulse ? 1.25 : 1)
                    .offset(x: target.minX, y: target.minY)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }

            callout(spotlight: spotlight)
                .frame(width: min(calloutWidth, size.width - margin * 2))
                .offset(calloutOrigin(target: target, size: size))
        }
    }

    private func callout(spotlight: TutorialSpotlight) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 4) {
                Text(spotlight.title)
                    .font(.headline)
                    .foregroundStyle(.primary)
                Text(spotlight.message)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 8) {
                Button {
                    let lessonID = spotlight.lessonID
                    controller.stop()
                    onBackToLesson(lessonID)
                } label: {
                    Label("Back to Lesson", systemImage: "chevron.backward")
                }
                Spacer(minLength: 0)
                Button("Got It") { controller.stop() }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
            }
            .controlSize(.regular)
        }
        .padding(14)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color.white.opacity(0.12), lineWidth: 1)
        )
        .shadow(color: .black.opacity(0.3), radius: 18, y: 8)
        .environment(\.colorScheme, .dark)
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isModal)
    }

    /// Below the target when there's room, else above it, else beside it; centred without one.
    private func calloutOrigin(target: CGRect?, size: CGSize) -> CGSize {
        let width = min(calloutWidth, size.width - margin * 2)
        let estimatedHeight: CGFloat = 120
        guard let target else {
            return CGSize(width: (size.width - width) / 2, height: (size.height - estimatedHeight) / 2)
        }
        let clampedX = min(max(target.midX - width / 2, margin), size.width - width - margin)
        if target.maxY + calloutGap + estimatedHeight + margin <= size.height {
            return CGSize(width: clampedX, height: target.maxY + calloutGap)
        }
        if target.minY - calloutGap - estimatedHeight >= margin {
            return CGSize(width: clampedX, height: target.minY - calloutGap - estimatedHeight)
        }
        // Tall targets (a panel): put it to the left, or the right, vertically centred.
        let y = min(max(target.midY - estimatedHeight / 2, margin), size.height - estimatedHeight - margin)
        if target.minX - calloutGap - width >= margin {
            return CGSize(width: target.minX - calloutGap - width, height: y)
        }
        return CGSize(width: min(target.maxX + calloutGap, size.width - width - margin), height: y)
    }

    private func playRingPulse() {
        ringPulse = false
        guard !reduceMotion else { return }
        withAnimation(.easeOut(duration: 1.0).repeatCount(2, autoreverses: false)) {
            ringPulse = true
        }
    }
}

/// The whole overlay with a rounded hole cut where the target is (even-odd fill).
private struct SpotlightScrim: Shape {
    let hole: CGRect?
    let cornerRadius: CGFloat

    func path(in rect: CGRect) -> Path {
        var path = Path(rect.insetBy(dx: -2000, dy: -2000))
        if let hole {
            path.addRoundedRect(in: hole, cornerSize: CGSize(width: cornerRadius, height: cornerRadius), style: .continuous)
        }
        return path
    }
}
