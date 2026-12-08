import SwiftUI

/// Colour for the Setup Wizard. Each kind of thing has one hue, used everywhere it
/// appears (a service's card, a device's row, a tile in the preview), so colour carries
/// meaning rather than decoration (U11). Neutral stays neutral.
enum OnboardingTint {
    static let planningCenter = Color.teal
    static let proPresenter = Color.orange
    static let liveStream = Color.red
    static let smartLights = Color.yellow
    static let console = Color.purple
    static let wireless = Color.blue
    // Audio inputs share consoles' hue: both are the sound side of the room.
    static let audioInput = Color.purple
    static let people = Color.pink
    static let content = Color.indigo
    static let time = Color.brown
    static let neutral = Color.gray

    static func device(_ kind: ExternalDeviceKind) -> Color {
        isWireless(kind) ? wireless : console
    }

    /// Wireless receivers; everything else the scan finds is a console or control target.
    static func isWireless(_ kind: ExternalDeviceKind) -> Bool {
        switch kind {
        case .shureWireless, .sennheiserWireless: return true
        case .audioConsole, .vistaConsole, .klangProcessor, .lightingConsole, .genericOsc: return false
        }
    }

    /// Tiles are tinted by where they come from: the device or input they show, or for
    /// starter tiles, what they're about.
    static func tile(_ candidate: OnboardingTileCandidate) -> Color {
        let key = candidate.key
        if key.hasPrefix("device:") { return wireless }
        if key.hasPrefix("input:") { return audioInput }
        switch key.replacingOccurrences(of: "starter:", with: "") {
        case "pcoRundown", "pcoTeamAssignments": return planningCenter
        case "rosterTeamAssignments", "person", "rosterPicker": return people
        case "time", "timecode": return time
        case "text", "image", "document", "webpage", "separator": return content
        default: return neutral
        }
    }
}

/// A rounded tile holding an SF Symbol in its tint, on a soft wash of the same hue.
struct OnboardingIconTile: View {
    let systemImage: String
    let tint: Color
    var size: CGFloat = 32

    var body: some View {
        Image(systemName: systemImage)
            .font(.system(size: size * 0.47, weight: .semibold))
            .foregroundStyle(tint)
            .frame(width: size, height: size)
            .background(
                RoundedRectangle(cornerRadius: size * 0.28, style: .continuous)
                    .fill(tint.opacity(0.16))
            )
            .overlay(
                RoundedRectangle(cornerRadius: size * 0.28, style: .continuous)
                    .strokeBorder(tint.opacity(0.22), lineWidth: 0.5)
            )
            .accessibilityHidden(true)
    }
}

/// A small capsule for a state: green with a check when something is done, quiet grey
/// otherwise. Always text plus colour, never colour alone (U14).
struct OnboardingStatusPill: View {
    let text: String
    let isDone: Bool

    var body: some View {
        HStack(spacing: 4) {
            if isDone {
                Image(systemName: "checkmark")
                    .font(.system(size: 9, weight: .bold))
            }
            Text(text)
                .font(.caption.weight(.medium))
        }
        .foregroundStyle(isDone ? Color.green : Color.secondary)
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(Capsule().fill(isDone ? Color.green.opacity(0.14) : Color.primary.opacity(0.06)))
        .fixedSize()
    }
}

/// A call to action drawn inside a card that is itself the button, so it reads as the
/// action without being a second, nested button.
struct OnboardingActionLabel: View {
    let title: String

    var body: some View {
        HStack(spacing: 3) {
            Text(title)
            Image(systemName: "chevron.right")
                .font(.system(size: 9, weight: .bold))
        }
        .font(.caption.weight(.semibold))
        .foregroundStyle(Color.accentColor)
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(Capsule().fill(Color.accentColor.opacity(0.12)))
        .fixedSize()
    }
}

/// Staged entrance for a step's cards: each fades up a few points, about 30ms after the
/// one before (M5). With Reduce Motion it's a plain fade (M13).
private struct OnboardingStaggerIn: ViewModifier {
    let index: Int
    @State private var isShown = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content
            .opacity(isShown ? 1 : 0)
            .offset(y: isShown || reduceMotion ? 0 : 8)
            .onAppear {
                guard !isShown else { return }
                let delay = Double(min(index, 8)) * 0.03
                withAnimation(reduceMotion ? .easeOut(duration: 0.15) : .spring(duration: 0.3, bounce: 0).delay(delay)) {
                    isShown = true
                }
            }
    }
}

extension View {
    func onboardingStaggerIn(_ index: Int) -> some View {
        modifier(OnboardingStaggerIn(index: index))
    }
}

/// Placeholder rows shaped like scan results, shown while a scan has found nothing yet
/// (R1). They appear after a short delay so a fast scan doesn't flash them, and pulse
/// gently; with Reduce Motion they hold still.
struct OnboardingSkeletonList: View {
    var rows = 3

    @State private var isVisible = false
    @State private var isDimmed = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        OnboardingGroupedList {
            ForEach(0..<rows, id: \.self) { index in
                HStack(spacing: 12) {
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .frame(width: 32, height: 32)
                    VStack(alignment: .leading, spacing: 6) {
                        Capsule().frame(width: [150, 120, 170][index % 3], height: 9)
                        Capsule().frame(width: [210, 180, 160][index % 3], height: 7)
                    }
                    Spacer()
                    Capsule().frame(width: 44, height: 20)
                }
                .foregroundStyle(Color.primary.opacity(0.07))
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
            }
        }
        .opacity(isVisible ? (isDimmed ? 0.55 : 1) : 0)
        .onAppear {
            withAnimation(.easeOut(duration: 0.2).delay(0.25)) { isVisible = true }
            guard !reduceMotion else { return }
            withAnimation(.easeInOut(duration: 1.1).repeatForever(autoreverses: true).delay(0.45)) {
                isDimmed = true
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Scanning")
    }
}
