import SwiftUI

/// The sign-in integrations the Services step offers, in Settings' order.
enum OnboardingServiceKind: String, CaseIterable, Identifiable {
    case pco = "Planning Center"
    case proPresenter = "ProPresenter"
    case liveStream = "Live Stream"
    case smartLights = "Smart Lights"

    var id: String { rawValue }

    var systemImage: String {
        switch self {
        case .pco: return "calendar"
        case .proPresenter: return "play.rectangle.on.rectangle"
        case .liveStream: return "antenna.radiowaves.left.and.right"
        case .smartLights: return "lightbulb.2"
        }
    }

    var tint: Color {
        switch self {
        case .pco: return OnboardingTint.planningCenter
        case .proPresenter: return OnboardingTint.proPresenter
        case .liveStream: return OnboardingTint.liveStream
        case .smartLights: return OnboardingTint.smartLights
        }
    }

    var subtitle: String {
        switch self {
        case .pco: return "Service plans, rundowns and team schedules"
        case .proPresenter: return "Slides and media playback"
        case .liveStream: return "Stream status and controls"
        case .smartLights: return "Light scenes during service"
        }
    }

    /// The card's call to action while the service isn't set up.
    var actionTitle: String {
        switch self {
        case .pco, .liveStream: return "Sign in"
        case .proPresenter, .smartLights: return "Set up"
        }
    }

    /// Whether this service reports a set-up state Relay can read from storage.
    var hasStatus: Bool { self != .smartLights }

    /// Mirrors `DashboardSettingsView.SettingsPage.visiblePages` so the wizard never
    /// shows a service that Settings would hide.
    static var visibleCases: [OnboardingServiceKind] {
        allCases.filter { kind in
            switch kind {
            case .liveStream: return LiveStreamFeatureFlags.isEnabled
            case .smartLights: return SmartLightFeatureFlags.isEnabled
            case .pco, .proPresenter: return true
            }
        }
    }
}

/// Stored set-up state for the Services step and the step rail, from the same keys as
/// Settings' status dots (never probes the network).
struct OnboardingServiceStatus {
    var pcoConnected: Bool
    var proPresenterHost: String
    var youTubeConnected: Bool

    func isDone(_ kind: OnboardingServiceKind) -> Bool {
        switch kind {
        case .pco: return pcoConnected
        case .proPresenter: return !proPresenterHost.trimmingCharacters(in: .whitespaces).isEmpty
        case .liveStream: return youTubeConnected
        case .smartLights: return false
        }
    }

    func doneText(_ kind: OnboardingServiceKind) -> String {
        switch kind {
        case .pco, .liveStream: return "Signed in"
        case .proPresenter: return "Host set"
        case .smartLights: return "Set up"
        }
    }

    /// "1 of 2 connected", counting only services with a readable state.
    var summary: String {
        let kinds = OnboardingServiceKind.visibleCases.filter(\.hasStatus)
        let done = kinds.filter(isDone).count
        return "\(done) of \(kinds.count) connected"
    }
}

/// Services step: a card per integration with its colour, what it's for and whether it's
/// set up. Choosing one opens its real Settings page in place, under a "Services" back
/// button, so the wizard's header and footer stay put. (A NavigationStack here gave the
/// sheet a toolbar on macOS, which pushed the header down and floated the footer.)
struct OnboardingConnectionsStepView: View {
    @State private var openKind: OnboardingServiceKind?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @AppStorage("dashboard_pco_connected") private var pcoConnected = false
    @AppStorage("propresenter_host") private var proPresenterHost = ""
    @AppStorage("dashboard_youtube_connected") private var youTubeConnected = false

    private var status: OnboardingServiceStatus {
        OnboardingServiceStatus(pcoConnected: pcoConnected, proPresenterHost: proPresenterHost, youTubeConnected: youTubeConnected)
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            if let openKind {
                detail(for: openKind)
                    .transition(reduceMotion ? .opacity : .asymmetric(
                        insertion: .offset(x: 24).combined(with: .opacity),
                        removal: .opacity
                    ))
            } else {
                cards
                    .transition(reduceMotion ? .opacity : .asymmetric(
                        insertion: .offset(x: -24).combined(with: .opacity),
                        removal: .opacity
                    ))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var animation: Animation {
        reduceMotion ? .easeInOut(duration: 0.2) : .spring(duration: 0.3, bounce: 0)
    }

    private var cards: some View {
        let status = status
        return ScrollView {
            VStack(spacing: 10) {
                ForEach(Array(OnboardingServiceKind.visibleCases.enumerated()), id: \.element) { index, kind in
                    serviceCard(kind, isDone: status.isDone(kind), doneText: status.doneText(kind))
                        .onboardingStaggerIn(index)
                }
            }
            .padding(.horizontal, 24)
            .padding(.bottom, 16)
        }
        .scrollBounceBehavior(.basedOnSize)
    }

    private func serviceCard(_ kind: OnboardingServiceKind, isDone: Bool, doneText: String) -> some View {
        Button {
            withAnimation(animation) { openKind = kind }
        } label: {
            HStack(spacing: 14) {
                OnboardingIconTile(systemImage: kind.systemImage, tint: kind.tint, size: 40)
                VStack(alignment: .leading, spacing: 2) {
                    Text(kind.rawValue)
                        .font(.body.weight(.semibold))
                        .foregroundStyle(.primary)
                    Text(kind.subtitle)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
                Spacer(minLength: 12)
                if isDone {
                    OnboardingStatusPill(text: doneText, isDone: true)
                } else {
                    OnboardingActionLabel(title: kind.actionTitle)
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, minHeight: 68, alignment: .leading)
        }
        .buttonStyle(OnboardingCardButtonStyle())
        .accessibilityLabel(kind.rawValue)
        .accessibilityValue(kind.hasStatus ? (isDone ? doneText : "Not set up") : "")
        .accessibilityHint("Opens \(kind.rawValue) settings")
    }

    private func detail(for kind: OnboardingServiceKind) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                withAnimation(animation) { openKind = nil }
            } label: {
                Label("Services", systemImage: "chevron.left")
                    .font(.subheadline.weight(.medium))
            }
            .buttonStyle(.borderless)
            .keyboardShortcut("[", modifiers: .command)
            .help("Back to services (⌘[)")
            .padding(.horizontal, 24)
            .padding(.bottom, 6)

            Divider()

            destination(for: kind)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }

    @ViewBuilder
    private func destination(for kind: OnboardingServiceKind) -> some View {
        switch kind {
        case .pco:
            DashboardPCOSettingsView()
        case .proPresenter:
            DashboardProPresenterSettingsView()
        case .liveStream:
            DashboardLiveStreamSettingsView()
        case .smartLights:
            DashboardSmartLightsSettingsView()
        }
    }
}

/// A whole card as a button: the card surface, a slightly stronger fill and ring on
/// hover, and a small press-in (M6). Hover and press only change colour and scale, so
/// they stay quick (M3).
struct OnboardingCardButtonStyle: ButtonStyle {
    var isSelected = false
    var cornerRadius: CGFloat = 12

    func makeBody(configuration: Configuration) -> some View {
        CardBody(configuration: configuration, isSelected: isSelected, cornerRadius: cornerRadius)
    }

    private struct CardBody: View {
        let configuration: ButtonStyleConfiguration
        let isSelected: Bool
        let cornerRadius: CGFloat
        @State private var isHovered = false
        @Environment(\.isEnabled) private var isEnabled

        var body: some View {
            let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            configuration.label
                .background(shape.fill(isSelected
                                       ? Color.accentColor.opacity(0.10)
                                       : Color.primary.opacity(configuration.isPressed ? 0.09 : (isHovered ? 0.065 : 0.04))))
                .overlay(shape.strokeBorder(isSelected
                                            ? Color.accentColor
                                            : Color.primary.opacity(isHovered ? 0.14 : 0.08),
                                            lineWidth: isSelected ? 2 : 1))
                .contentShape(shape)
                .scaleEffect(configuration.isPressed ? 0.98 : 1)
                .opacity(isEnabled ? 1 : 0.5)
                .animation(.easeOut(duration: 0.12), value: isHovered)
                .animation(.easeOut(duration: 0.15), value: configuration.isPressed)
                .onHover { isHovered = $0 }
        }
    }
}

/// Press and hover feedback for a whole wizard row: a quiet highlight, no scale, since
/// rows are frequent, list-like targets (M3).
struct OnboardingRowButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        RowBody(configuration: configuration)
    }

    private struct RowBody: View {
        let configuration: ButtonStyleConfiguration
        @State private var isHovered = false
        @Environment(\.isEnabled) private var isEnabled

        var body: some View {
            configuration.label
                .background(Color.primary.opacity(configuration.isPressed ? 0.08 : (isHovered ? 0.04 : 0)))
                .opacity(isEnabled ? 1 : 0.5)
                .animation(.easeOut(duration: 0.12), value: isHovered)
                .onHover { isHovered = $0 }
        }
    }
}
