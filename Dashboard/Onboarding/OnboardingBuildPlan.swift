import Foundation
import CoreGraphics

/// What the Build step would create: tiles from the user's setup (checked unless they
/// unchecked them) and starter tiles (unchecked unless they picked them), laid out the way
/// the canvas's Distribute command would. Pure, so the step's preview, its Create button
/// and the tests all agree.
struct OnboardingBuildPlan {
    var setupCandidates: [OnboardingTileCandidate]
    var starterCandidates: [OnboardingTileCandidate]
    /// Saved devices that give no tile of their own (consoles, OSC targets).
    var devicesWithoutTiles: Int
    var canvasSize: CGSize

    var includedCandidates: [OnboardingTileCandidate] {
        (setupCandidates + starterCandidates).filter(\.isIncluded)
    }

    /// Where each included tile goes, keyed by candidate ID. Empty when nothing is picked,
    /// or when the picks can't all fit at the minimum tile size (see `fits`).
    var frames: [UUID: CGRect] {
        OnboardingReviewLayout.layout(candidateIDs: includedCandidates.map(\.id), canvasSize: canvasSize)
    }

    /// Whether every picked tile fits on the canvas at the minimum tile size.
    var fits: Bool {
        let count = includedCandidates.count
        if count < 2 { return true }
        return TileDistribution.canDistribute(count: count, axis: .horizontal, canvasSize: canvasSize)
    }

    static func make(
        devices: [ExternalDeviceConfig],
        inputs: [AudioInputConfig],
        starterEntries: [DashboardModuleCatalogItem],
        excludedSetupKeys: Set<String>,
        selectedStarterIDs: Set<String>,
        canvasSize: CGSize
    ) -> OnboardingBuildPlan {
        let deviceCandidates = devices.filter(\.isEnabled).compactMap(OnboardingTileCandidateFactory.candidate(for:))
        let inputCandidates = inputs.map(OnboardingTileCandidateFactory.candidate(for:))
        let setup = (deviceCandidates + inputCandidates).map { candidate -> OnboardingTileCandidate in
            var candidate = candidate
            candidate.isIncluded = !excludedSetupKeys.contains(candidate.key)
            return candidate
        }
        let starters = starterEntries.map { entry -> OnboardingTileCandidate in
            var candidate = OnboardingTileCandidateFactory.candidate(for: entry)
            candidate.isIncluded = selectedStarterIDs.contains(entry.id)
            return candidate
        }
        let withoutTiles = devices.filter { $0.isEnabled && OnboardingTileCandidateFactory.candidate(for: $0) == nil }.count
        return OnboardingBuildPlan(
            setupCandidates: setup,
            starterCandidates: starters,
            devicesWithoutTiles: withoutTiles,
            canvasSize: canvasSize
        )
    }
}
