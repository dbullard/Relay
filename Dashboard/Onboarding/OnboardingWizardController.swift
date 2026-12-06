import Foundation
import Combine
import CoreGraphics

enum OnboardingStep: CaseIterable {
    case services
    case devices
    case build

    /// Short name for the numbered step row (also shown on Home's Guided card).
    var shortTitle: String {
        switch self {
        case .services: return "Services"
        case .devices: return "Devices"
        case .build: return "Build"
        }
    }
}

/// The canvas sizes the Build step offers: the same three Home offers for a blank canvas.
enum OnboardingCanvasChoice: String, CaseIterable, Identifiable {
    case thisDisplay
    case hd
    case uhd

    var id: String { rawValue }

    var title: String {
        switch self {
        case .thisDisplay: return "This Display"
        case .hd: return "HD"
        case .uhd: return "4K"
        }
    }

    func size(screen: CGSize) -> CGSize {
        switch self {
        case .thisDisplay: return screen
        case .hd: return CGSize(width: 1920, height: 1080)
        case .uhd: return CGSize(width: 3840, height: 2160)
        }
    }
}

/// Owns the Setup Wizard's step navigation and the Build step's choices, kept as a
/// @StateObject on DashboardRootView.
///
/// Services and Devices write straight to their real stores as the user works, so
/// nothing there needs saving or is lost when the wizard closes. Build's choices (which
/// tiles, the name, the canvas size) live here so they survive Back and Continue; they
/// reset on every `start()`.
final class OnboardingWizardController: ObservableObject {
    @Published var isPresented: Bool = false
    @Published private(set) var step: OnboardingStep = .services
    @Published private(set) var activeSteps: [OnboardingStep] = []
    /// Which way the last step change went, so the content slides the matching way.
    @Published private(set) var isMovingForward: Bool = true

    /// Starter tiles the user checked, by catalog ID.
    @Published var selectedStarterIDs: Set<String> = []
    /// Tiles from the user's setup (devices, audio inputs) that they unchecked, by
    /// `OnboardingTileCandidate.key`. Setup tiles start checked, so only exclusions are kept.
    @Published var excludedSetupKeys: Set<String> = []
    /// Name for the dashboard's first tab (the document itself stays Untitled until saved).
    @Published var dashboardName: String = "Tab 1"
    @Published var canvasChoice: OnboardingCanvasChoice = .thisDisplay
    /// Whether Build has applied its starting picks yet this run.
    @Published var hasSeededStarterTiles: Bool = false

    var currentIndex: Int {
        activeSteps.firstIndex(of: step) ?? 0
    }

    var isFirstStep: Bool { currentIndex == 0 }
    var isLastStep: Bool { currentIndex == activeSteps.count - 1 }

    func start() {
        activeSteps = OnboardingStep.allCases
        step = activeSteps[0]
        isMovingForward = true
        selectedStarterIDs = []
        excludedSetupKeys = []
        dashboardName = "Tab 1"
        canvasChoice = .thisDisplay
        hasSeededStarterTiles = false
        isPresented = true
    }

    func stop() {
        isPresented = false
    }

    /// Moves to the next step. On the last step this does nothing: finishing is the
    /// Build step's Create Dashboard, which also closes the wizard.
    func next() {
        guard let idx = activeSteps.firstIndex(of: step), idx + 1 < activeSteps.count else { return }
        isMovingForward = true
        step = activeSteps[idx + 1]
    }

    func back() {
        guard let idx = activeSteps.firstIndex(of: step), idx > 0 else { return }
        isMovingForward = false
        step = activeSteps[idx - 1]
    }

    /// Opens any active step directly (the step rail). Content slides the way of travel.
    func go(to target: OnboardingStep) {
        guard target != step,
              let from = activeSteps.firstIndex(of: step),
              let to = activeSteps.firstIndex(of: target) else { return }
        isMovingForward = to > from
        step = target
    }
}

extension Notification.Name {
    /// Posted by Home's Guided card, the macOS File menu's and iOS ellipsis menu's
    /// "New from Setup Wizard…" items, and the first-run prompt, to open the wizard.
    static let relayStartOnboardingWizard = Notification.Name("Relay.StartOnboardingWizard")
}
