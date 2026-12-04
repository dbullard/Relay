import SwiftUI

// MARK: - View activity gating (Canvas vs Graph)

struct RelayIsActiveSideKey: EnvironmentKey {
    static let defaultValue: Bool = true
}

extension EnvironmentValues {
    var prodLinkIsActiveSide: Bool {
        get { self[RelayIsActiveSideKey.self] }
        set { self[RelayIsActiveSideKey.self] = newValue }
    }
}

/// Whether the view side should perform heavy work (cache refresh, large list building, etc.).
/// Unlike `prodLinkIsActiveSide`, this stays false for the hidden side even during flip transitions.
struct RelayIsWorkEnabledKey: EnvironmentKey {
    static let defaultValue: Bool = true
}

extension EnvironmentValues {
    var prodLinkIsWorkEnabled: Bool {
        get { self[RelayIsWorkEnabledKey.self] }
        set { self[RelayIsWorkEnabledKey.self] = newValue }
    }
}

struct FlipContainer<Front: View, Back: View>: View {
    let isFlipped: Bool
    let duration: Double
    let front: Front
    let back: Back
    let onFlipBegan: ((Bool) -> Void)?
    let onFlipCompleted: ((Bool) -> Void)?

    // Keep both sides mounted; we only gate heavy work via environment while inactive.
    @State private var isTransitioning: Bool = false
    /// The side the faces are drawn for. Follows `isFlipped` inside `withAnimation`,
    /// so the completion callback knows when the turn has actually finished.
    @State private var displayedFlipped: Bool
    /// Bumped per flip, so an interrupted flip's completion doesn't end the newer one.
    @State private var flipGeneration = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(
        isFlipped: Bool,
        duration: Double = 0.3,
        onFlipBegan: ((Bool) -> Void)? = nil,
        onFlipCompleted: ((Bool) -> Void)? = nil,
        @ViewBuilder front: () -> Front,
        @ViewBuilder back: () -> Back
    ) {
        self.isFlipped = isFlipped
        self._displayedFlipped = State(initialValue: isFlipped)
        self.duration = duration
        self.onFlipBegan = onFlipBegan
        self.onFlipCompleted = onFlipCompleted
        self.front = front()
        self.back = back()
    }

    private var frontIsActive: Bool {
        // Front is active when not flipped, and also during transition so it can animate smoothly.
        !isFlipped || isTransitioning
    }

    private var backIsActive: Bool {
        // Back is active when flipped, and also during transition so it can animate smoothly.
        isFlipped || isTransitioning
    }

    private var frontWorkEnabled: Bool {
        // During the flip transition, both sides need live content so the
        // switch animates between two live views instead of into a blank one.
        !isFlipped || isTransitioning
    }

    private var backWorkEnabled: Bool {
        isFlipped || isTransitioning
    }

    var body: some View {
        let progress: Double = displayedFlipped ? 1 : 0
        ZStack {
            // Each side renders as one flattened layer, so the zoom only scales and fades
            // two layers. The old 3D turn made macOS draw extra window-sized copies
            // off-screen (a transient ~1 GB on a large dashboard), and drawing every tile's
            // glass live held ~230 MB more graphics memory on a large canvas at rest.
            front
                .compositingGroup()
                .modifier(ZoomThroughEffect(progress: progress, isBack: false, zooms: !reduceMotion))
                .environment(\.prodLinkIsActiveSide, frontIsActive)
                .environment(\.prodLinkIsWorkEnabled, frontWorkEnabled)

            back
                .compositingGroup()
                .modifier(ZoomThroughEffect(progress: progress, isBack: true, zooms: !reduceMotion))
                .environment(\.prodLinkIsActiveSide, backIsActive)
                .environment(\.prodLinkIsWorkEnabled, backWorkEnabled)
        }
        .onChange(of: isFlipped, initial: false) { _, newValue in
            isTransitioning = true
            onFlipBegan?(newValue)

            flipGeneration &+= 1
            let generation = flipGeneration
            // Under Reduce Motion the views crossfade in place.
            let animation: Animation = reduceMotion
                ? .easeInOut(duration: min(duration, 0.2))
                : .easeInOut(duration: duration)
            withAnimation(animation) {
                displayedFlipped = newValue
            } completion: {
                // A switch that was interrupted by a newer one completes late; only
                // the latest one may end the transition.
                guard generation == flipGeneration else { return }
                isTransitioning = false
                onFlipCompleted?(isFlipped)
            }
        }
    }
}

/// Moves between the two views of a `FlipContainer` in depth rather than sideways, so it
/// reads as changing mode, not paging. Going to the back (`progress` 0 → 1) the front grows
/// slightly and fades out while the back settles in from slightly smaller; going back runs
/// it in reverse (the back shrinks away, the front settles in from slightly larger).
private struct ZoomThroughEffect: ViewModifier, Animatable {
    var progress: Double
    let isBack: Bool
    /// False under Reduce Motion: a plain crossfade.
    let zooms: Bool

    /// How far each view scales over the switch.
    private static let depth = 0.06

    var animatableData: Double {
        get { progress }
        set { progress = newValue }
    }

    func body(content: Content) -> some View {
        let p = min(max(progress, 0), 1)
        let scale = zooms ? (isBack ? 1 - Self.depth * (1 - p) : 1 + Self.depth * p) : 1
        content
            .scaleEffect(scale)
            .opacity(isBack ? p : 1 - p)
    }
}
