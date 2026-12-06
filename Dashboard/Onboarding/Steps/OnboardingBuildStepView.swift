import SwiftUI

/// Build step: one screen to pick tiles, name the first tab and choose the canvas size,
/// with a live preview. Tiles from your setup are a checklist; starter tiles are a grid of
/// cards, each in its kind's colour, with an accent ring and check when picked. Replaces the old Starter Tiles and Review steps, which were the
/// same checklist-and-preview screen twice (U27).
///
/// Tiles from the user's setup start checked; starter tiles start unchecked, except PCO
/// Rundown once Planning Center is signed in (U21). Choices live on the controller so they
/// survive Back. The footer's Create Dashboard builds the same `OnboardingBuildPlan`.
struct OnboardingBuildStepView: View {
    @ObservedObject var controller: OnboardingWizardController

    @ObservedObject private var devicesStore = ExternalDevicesStore.shared
    @ObservedObject private var boundsStore = DashboardCanvasBoundsStore.shared
    @State private var starterEntries: [DashboardModuleCatalogItem] = []
    @State private var isShowingAudioInputs = false
    @AppStorage("dashboard_pco_connected") private var pcoConnected = false

    private var screenSize: CGSize { boundsStore.currentScreenBoundsSize() }

    private var plan: OnboardingBuildPlan {
        OnboardingBuildPlan.make(
            devices: devicesStore.devices,
            inputs: AudioInputsConfigStore.shared.inputs,
            starterEntries: starterEntries,
            excludedSetupKeys: controller.excludedSetupKeys,
            selectedStarterIDs: controller.selectedStarterIDs,
            canvasSize: controller.canvasChoice.size(screen: screenSize)
        )
    }

    var body: some View {
        let plan = plan
        HStack(alignment: .top, spacing: 20) {
            tileList(plan)
                .frame(width: 290)
            VStack(alignment: .leading, spacing: 14) {
                nameField
                OnboardingPreviewCanvas(plan: plan)
                canvasSizePicker
            }
            .frame(maxWidth: .infinity, alignment: .topLeading)
        }
        .padding(.horizontal, 24)
        .padding(.bottom, 16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onAppear(perform: loadStarterEntries)
        .sheet(isPresented: $isShowingAudioInputs) {
            AudioInputsConfigView(initialTab: .measurement, presentationStyle: .standalone)
        }
    }

    // MARK: Tile list

    private func tileList(_ plan: OnboardingBuildPlan) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                OnboardingSectionLabel("From your setup")
                if plan.setupCandidates.isEmpty {
                    Text("Wireless receivers and audio inputs you set up get a tile here.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    OnboardingGroupedList {
                        ForEach(plan.setupCandidates, id: \.key) { candidate in
                            toggleRow(candidate) { toggleSetup(candidate) }
                        }
                    }
                    .onboardingStaggerIn(0)
                }
                if plan.devicesWithoutTiles > 0 {
                    Text(plan.devicesWithoutTiles == 1
                         ? "1 console is saved for Automation. Consoles don't get a tile."
                         : "\(plan.devicesWithoutTiles) consoles are saved for Automation. Consoles don't get a tile.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Button("Add a Measurement Mic…") { isShowingAudioInputs = true }
                    .buttonStyle(.borderless)
                    .font(.caption)
                    .help("Set up an audio input for a real-time analyzer tile")

                OnboardingSectionLabel("Starter tiles")
                    .padding(.top, 10)
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)], spacing: 8) {
                    ForEach(Array(plan.starterCandidates.enumerated()), id: \.element.key) { index, candidate in
                        starterCard(candidate) { toggleStarter(candidate) }
                            .onboardingStaggerIn(index + 1)
                    }
                }
            }
            .padding(.bottom, 4)
        }
        .scrollBounceBehavior(.basedOnSize)
    }

    private func toggleRow(_ candidate: OnboardingTileCandidate, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            OnboardingChecklistRow(
                icon: candidate.systemImage,
                title: candidate.title,
                subtitle: candidate.subtitle,
                tint: OnboardingTint.tile(candidate)
            ) {
                OnboardingCheckmark(isChecked: candidate.isIncluded)
            }
        }
        .buttonStyle(OnboardingRowButtonStyle())
        .onboardingChecklistCheckedState(candidate.isIncluded)
    }

    /// A starter tile as a card: its icon in its colour, the name and one line about it.
    /// Picked cards get the accent ring and a filled check (U14, I4).
    private func starterCard(_ candidate: OnboardingTileCandidate, action: @escaping () -> Void) -> some View {
        let isPicked = candidate.isIncluded
        return Button(action: action) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .top) {
                    OnboardingIconTile(systemImage: candidate.systemImage, tint: OnboardingTint.tile(candidate), size: 28)
                    Spacer(minLength: 4)
                    Image(systemName: isPicked ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 15))
                        .foregroundStyle(isPicked ? Color.accentColor : Color.secondary.opacity(0.6))
                        .contentTransition(.symbolEffect(.replace))
                        .accessibilityHidden(true)
                }
                VStack(alignment: .leading, spacing: 1) {
                    Text(candidate.title)
                        .font(.callout.weight(.semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(candidate.subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            .padding(10)
            // Cards in a row share the taller one's height.
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .buttonStyle(OnboardingCardButtonStyle(isSelected: isPicked, cornerRadius: 10))
        .help(candidate.subtitle)
        .accessibilityLabel(candidate.title)
        .onboardingChecklistCheckedState(isPicked)
    }

    private func toggleSetup(_ candidate: OnboardingTileCandidate) {
        if controller.excludedSetupKeys.contains(candidate.key) {
            controller.excludedSetupKeys.remove(candidate.key)
        } else {
            controller.excludedSetupKeys.insert(candidate.key)
        }
    }

    private func toggleStarter(_ candidate: OnboardingTileCandidate) {
        guard let entry = starterEntries.first(where: { OnboardingTileCandidateFactory.starterKey($0.id) == candidate.key }) else { return }
        if controller.selectedStarterIDs.contains(entry.id) {
            controller.selectedStarterIDs.remove(entry.id)
        } else {
            controller.selectedStarterIDs.insert(entry.id)
        }
    }

    private func loadStarterEntries() {
        starterEntries = OnboardingStarterTileCatalog.availableEntries()
        guard !controller.hasSeededStarterTiles else { return }
        controller.hasSeededStarterTiles = true
        if pcoConnected {
            controller.selectedStarterIDs.insert("pcoRundown")
        }
    }

    // MARK: Name and size

    private var nameField: some View {
        VStack(alignment: .leading, spacing: 4) {
            // The name goes on the first tab; the document is named when it's saved (W1).
            Text("Tab name")
                .font(.caption)
                .foregroundStyle(.secondary)
            TextField("Tab name", text: $controller.dashboardName, prompt: Text("Tab 1"))
                .textFieldStyle(.roundedBorder)
                .labelsHidden()
        }
    }

    private var canvasSizePicker: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Canvas size")
                .font(.caption)
                .foregroundStyle(.secondary)
            HStack(spacing: 10) {
                ForEach(OnboardingCanvasChoice.allCases) { choice in
                    let size = choice.size(screen: screenSize)
                    let isSelected = controller.canvasChoice == choice
                    Button {
                        controller.canvasChoice = choice
                    } label: {
                        LaunchCanvasTileLabel(
                            title: choice.title,
                            detail: "\(Int(size.width)) × \(Int(size.height))",
                            canvasSize: size,
                            isSelected: isSelected
                        )
                    }
                    .buttonStyle(LaunchTileButtonStyle(isSelected: isSelected))
                    .accessibilityLabel("\(choice.title), \(Int(size.width)) by \(Int(size.height))")
                    .accessibilityAddTraits(isSelected ? .isSelected : [])
                }
            }
            Text("Change it later with Canvas Size…")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }
}
