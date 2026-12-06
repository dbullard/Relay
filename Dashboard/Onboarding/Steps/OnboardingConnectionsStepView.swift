import SwiftUI

/// Services step: the sign-in integrations, each with its Settings status dot. Choosing
/// one opens its real Settings page in place, under a "Services" back button, so the
/// wizard's header and footer stay put. (A NavigationStack here gave the sheet a toolbar
/// on macOS, which pushed the header down and floated the footer mid-sheet.)
struct OnboardingConnectionsStepView: View {
    private enum ConnectionKind: String, CaseIterable, Identifiable {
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

        var subtitle: String {
            switch self {
            case .pco: return "Service plans, rundowns and team schedules"
            case .proPresenter: return "Slides and media playback"
            case .liveStream: return "Stream status and controls"
            case .smartLights: return "Light scenes during service"
            }
        }

        var status: IntegrationStatusDot.Integration? {
            switch self {
            case .pco: return .planningCenter
            case .proPresenter: return .proPresenter
            case .liveStream: return .liveStream
            case .smartLights: return nil
            }
        }

        /// Mirrors `DashboardSettingsView.SettingsPage.visiblePages` so the wizard never
        /// shows a row that Settings would hide.
        static var visibleCases: [ConnectionKind] {
            allCases.filter { kind in
                switch kind {
                case .liveStream: return LiveStreamFeatureFlags.isEnabled
                case .smartLights: return SmartLightFeatureFlags.isEnabled
                case .pco, .proPresenter: return true
                }
            }
        }
    }

    @State private var openKind: ConnectionKind?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack(alignment: .topLeading) {
            if let openKind {
                detail(for: openKind)
                    .transition(reduceMotion ? .opacity : .asymmetric(
                        insertion: .offset(x: 24).combined(with: .opacity),
                        removal: .opacity
                    ))
            } else {
                list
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

    private var list: some View {
        ScrollView {
            OnboardingGroupedList {
                ForEach(ConnectionKind.visibleCases) { kind in
                    Button {
                        withAnimation(animation) { openKind = kind }
                    } label: {
                        OnboardingChecklistRow(icon: kind.systemImage, title: kind.rawValue, subtitle: kind.subtitle) {
                            HStack(spacing: 8) {
                                if let status = kind.status {
                                    IntegrationStatusDot(integration: status, showsLabel: true)
                                }
                                Image(systemName: "chevron.right")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.tertiary)
                                    .accessibilityHidden(true)
                            }
                        }
                    }
                    .buttonStyle(OnboardingRowButtonStyle())
                    .accessibilityHint("Opens \(kind.rawValue) settings")
                }
            }
            .padding(.horizontal, 24)
            .padding(.bottom, 16)
        }
    }

    private func detail(for kind: ConnectionKind) -> some View {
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
    private func destination(for kind: ConnectionKind) -> some View {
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
