import SwiftUI

/// The Setup Wizard sheet: three steps (Services, Devices, Build) in the same chrome as
/// the New Dashboard sheet, a title and subtitle, the numbered step row from Home's Guided
/// card, and buttons bottom-right behind a divider.
///
/// One fixed size on macOS so the sheet never jumps between steps. Return continues (or
/// creates on the last step), ⌘[ goes back, Esc closes. Steps slide in a short way in the
/// direction of travel and cross-fade out (M5, M15); with Reduce Motion they only
/// cross-fade (M13).
struct OnboardingWizardView: View {
    @ObservedObject var controller: OnboardingWizardController
    let onCreateDashboard: (_ candidates: [OnboardingTileCandidate], _ canvasSize: CGSize, _ name: String) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ObservedObject private var devicesStore = ExternalDevicesStore.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            ZStack(alignment: .topLeading) {
                stepContent
                    .id(controller.step)
                    .transition(stepTransition)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .clipped()
            footer
        }
        #if os(macOS)
        .frame(width: 760, height: 620)
        #else
        .presentationSizing(.page)
        #endif
    }

    // MARK: Header

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title(for: controller.step))
                .font(.title2.weight(.bold))
                .accessibilityAddTraits(.isHeader)
            Text(subtitle(for: controller.step))
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            OnboardingStepChips(steps: controller.activeSteps, current: controller.step)
                .padding(.top, 6)
        }
        .padding(.horizontal, 24)
        .padding(.top, 22)
        .padding(.bottom, 14)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func title(for step: OnboardingStep) -> String {
        switch step {
        case .services: return "Connect your services"
        case .devices: return "Find your devices"
        case .build: return "Build your dashboard"
        }
    }

    private func subtitle(for step: OnboardingStep) -> String {
        switch step {
        case .services: return "Sign in to the apps this Mac should talk to. Skip any you don't use; they're in Settings later."
        case .devices: return "Mixers and wireless receivers on this network. Devices you add are saved right away."
        case .build: return "Pick what goes on it. You can move tiles and add more afterwards."
        }
    }

    // MARK: Content

    @ViewBuilder
    private var stepContent: some View {
        switch controller.step {
        case .services:
            OnboardingConnectionsStepView()
        case .devices:
            OnboardingDevicesStepView()
        case .build:
            OnboardingBuildStepView(controller: controller)
        }
    }

    private var stepTransition: AnyTransition {
        if reduceMotion { return .opacity }
        let distance: CGFloat = controller.isMovingForward ? 24 : -24
        return .asymmetric(
            insertion: .offset(x: distance).combined(with: .opacity),
            removal: .opacity
        )
    }

    private var stepAnimation: Animation {
        reduceMotion ? .easeInOut(duration: 0.2) : .spring(duration: 0.3, bounce: 0)
    }

    // MARK: Footer

    private var footer: some View {
        VStack(spacing: 0) {
            Divider()
            HStack(spacing: 8) {
                // Everything set up so far is already saved in its own store, and no
                // dashboard exists until Create, so closing never loses a dashboard.
                Button("Close") { controller.stop() }
                    .keyboardShortcut(.cancelAction)
                    .help("Close setup. Services and devices you set up are kept.")

                Spacer(minLength: 12)

                if !controller.isFirstStep {
                    Button("Back") {
                        withAnimation(stepAnimation) { controller.back() }
                    }
                    .keyboardShortcut("[", modifiers: .command)
                    .help("Back (⌘[)")
                }

                if controller.isLastStep {
                    createButton
                } else {
                    Button("Continue") {
                        withAnimation(stepAnimation) { controller.next() }
                    }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                }
            }
            .controlSize(.large)
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
        }
    }

    private var createButton: some View {
        let plan = currentPlan()
        return Button("Create Dashboard") {
            let plan = currentPlan()
            onCreateDashboard(plan.includedCandidates, plan.canvasSize, trimmedName)
            controller.stop()
        }
        .buttonStyle(.borderedProminent)
        .keyboardShortcut(.defaultAction)
        .disabled(!plan.fits)
        .help(plan.fits ? "Create the dashboard and close setup" : "Too many tiles for this canvas size")
    }

    private var trimmedName: String {
        let name = controller.dashboardName.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? "Tab 1" : name
    }

    /// The same plan the Build step shows, built from the stores and the controller.
    private func currentPlan() -> OnboardingBuildPlan {
        OnboardingBuildPlan.make(
            devices: devicesStore.devices,
            inputs: AudioInputsConfigStore.shared.inputs,
            starterEntries: OnboardingStarterTileCatalog.availableEntries(),
            excludedSetupKeys: controller.excludedSetupKeys,
            selectedStarterIDs: controller.selectedStarterIDs,
            canvasSize: controller.canvasChoice.size(screen: DashboardCanvasBoundsStore.shared.currentScreenBoundsSize())
        )
    }
}
