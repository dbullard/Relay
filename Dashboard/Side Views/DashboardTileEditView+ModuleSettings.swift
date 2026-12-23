import SwiftUI

#if os(macOS)
import CoreAudio
#endif

extension DashboardTileEditView {

    /// Applies `change` to the local copy (for an immediate UI refresh), then writes it to the
    /// tile through the inspector's undo path, named "Change <settingsName> Settings".
    /// A drag or a burst of typing in one module's settings becomes a single undo step.
    func commitModuleEdit(
        _ moduleID: UUID,
        settingsName: String,
        _ change: (inout DashboardModuleModel) -> Void
    ) {
        guard let idx = editableModules.firstIndex(where: { $0.id == moduleID }) else { return }
        change(&editableModules[idx])
        onCommitModuleChange(moduleID, TileEditorCopy.moduleSettingsActionName(settingsName), change)
    }

    @ViewBuilder func moduleSettings_person(module: DashboardModuleModel) -> some View {
        // Module-owned settings (PersonTileView.swift)
        let moduleID = module.id
        let initialModel: PersonTileModel = {
            if case .person(let personModel) = module.kind {
                return personModel
            }
            return PersonTileModel(name: "Person", role: "Role", initials: "P")
        }()
        let personBinding = Binding<PersonTileModel>(
            get: {
                if let latest = editableModules.first(where: { $0.id == moduleID }),
                   case .person(let personModel) = latest.kind {
                    return personModel
                }
                return initialModel
            },
            set: { newValue in
                commitModuleEdit(moduleID, settingsName: "Person") { $0.kind = .person(newValue) }
                persistChanges()
            }
        )

        // Full catalog of positions by Team (preferred). This enables a Team picker
        // and prevents position options from disappearing week-to-week.
        let positionsByTeamName: [String: [String]] = tab.pcoTeamPositionsByTeamName ?? [:]
        let assignmentCandidates = tab.pcoPositionAssignmentCandidates ?? [:]

        // Legacy flat list (used when the settings view is in legacy mode or as a fallback).
        // IMPORTANT: make this a union across ALL available teams, not just the currently
        // selected team name, so multi-team tabs (Band/Orchestra/Singers) keep all options.
        let positions: [String] = {
            if !positionsByTeamName.isEmpty {
                var set = Set<String>()
                for list in positionsByTeamName.values {
                    for p in list {
                        let trimmed = p.trimmingCharacters(in: .whitespacesAndNewlines)
                        if !trimmed.isEmpty { set.insert(trimmed) }
                    }
                }
                return Array(set).sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
            }

            // Fallback: only positions that are assigned in the current plan
            return (
                tab.pcoAllPositionAssignments?.keys.map { $0 } ??
                tab.pcoPositionAssignments?.keys.map { $0 } ??
                []
            ).sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
        }()

        PersonModuleSettingsView(
            model: personBinding,
            isPCOConfigured: (tab.serviceTypeID != nil),
            availablePositions: positions,
            availablePositionsByTeamName: positionsByTeamName,
            assignmentCandidatesByLookupKey: assignmentCandidates,
            onPersist: { persistChanges() }
        )
    }

    @ViewBuilder func moduleSettings_pcoRundown(module: DashboardModuleModel) -> some View {
        let moduleID = module.id

        // Bind directly into this module's PCO config.
        let configBinding = Binding<PCOModuleConfig>(
            get: {
                editableModules.first(where: { $0.id == moduleID })?.pcoConfig ?? PCOModuleConfig.rundownDefault()
            },
            set: { newValue in
                guard let idx = editableModules.firstIndex(where: { $0.id == moduleID }) else { return }

                // Update local copy for immediate UI refresh.
                editableModules[idx].pcoConfig = newValue

                // Push through the existing callback so the live tile updates.
                onUpdatePCOModuleConfig(moduleID, newValue)

                // Persist any tile-level formatting that needs save callbacks.
                persistChanges()
            }
        )

        PCOModuleSettingsInspector(
            config: configBinding,
            tab: tab,
            onPersist: { persistChanges() },
            onOpenTabSettings: onOpenPCOTabSettings
        )
    }

    @ViewBuilder func moduleSettings_pcoTeamAssignments(module: DashboardModuleModel) -> some View {
        let moduleID = module.id

        let configBinding = Binding<PCOModuleConfig>(
            get: {
                editableModules.first(where: { $0.id == moduleID })?.pcoConfig ?? PCOModuleConfig.teamAssignmentsDefault()
            },
            set: { newValue in
                guard let idx = editableModules.firstIndex(where: { $0.id == moduleID }) else { return }
                editableModules[idx].pcoConfig = newValue
                onUpdatePCOModuleConfig(moduleID, newValue)
                persistChanges()
            }
        )

        // Filter the cached team assignments by this module's selected
        // teams (or the tab's selection when none is set on the module)
        // so the per-assignment editor only shows relevant rows.
        let cachedAssignments: [PCOTeamAssignmentRow] = {
            let allowedTeamRaw = editableModules.first(where: { $0.id == moduleID })?.pcoConfig?.teamName
                ?? tab.teamName ?? ""
            let allowedTeams = Set(
                allowedTeamRaw
                    .components(separatedBy: "||")
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { !$0.isEmpty }
            )
            guard !allowedTeams.isEmpty else { return tab.pcoCachedTeamAssignments }
            return tab.pcoCachedTeamAssignments.filter { row in
                let team = (row.teamName ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                return allowedTeams.contains(team)
            }
        }()

        PCOTeamAssignmentsSettingsInspector(
            config: configBinding,
            tab: tab,
            sharedRosters: sharedRosters,
            cachedAssignments: cachedAssignments,
            onPersist: { persistChanges() },
            onOpenTabSettings: onOpenPCOTabSettings
        )
    }

    @ViewBuilder func moduleSettings_rosterTeamAssignments(module: DashboardModuleModel) -> some View {
        let moduleID = module.id

        let configBinding = Binding<RosterTeamAssignmentsConfig>(
            get: {
                editableModules.first(where: { $0.id == moduleID })?.rosterTeamAssignmentsConfig
                    ?? RosterTeamAssignmentsConfig.defaults()
            },
            set: { newValue in
                commitModuleEdit(moduleID, settingsName: "Roster Team Assignments") {
                    $0.rosterTeamAssignmentsConfig = newValue
                }
                persistChanges()
            }
        )

        RosterTeamAssignmentsSettingsInspector(
            config: configBinding,
            tab: tab,
            sharedRosters: sharedRosters,
            onPersist: { persistChanges() }
        )
    }

    @ViewBuilder func moduleSettings_time(module: DashboardModuleModel) -> some View {
        let moduleID = module.id

        let configBinding = Binding<TimeModuleConfig>(
            get: {
                editableModules.first(where: { $0.id == moduleID })?.timeConfig ?? TimeModuleConfig.default()
            },
            set: { newValue in
                guard let idx = editableModules.firstIndex(where: { $0.id == moduleID }) else { return }
                editableModules[idx].timeConfig = newValue
                onUpdateTimeModuleConfig(moduleID, newValue)
                persistChanges()
            }
        )

        TimeModuleSettingsHost(
            config: configBinding,
            onPersist: { persistChanges() }
        )
    }

    @ViewBuilder func moduleSettings_timecode(module: DashboardModuleModel) -> some View {
        let moduleID = module.id

        let configBinding = Binding<TimecodeModuleConfig>(
            get: {
                editableModules.first(where: { $0.id == moduleID })?.timecodeConfig ?? TimecodeModuleConfig.default()
            },
            set: { newValue in
                guard let idx = editableModules.firstIndex(where: { $0.id == moduleID }) else { return }
                editableModules[idx].timecodeConfig = newValue
                onUpdateTimecodeModuleConfig(moduleID, newValue)
                persistChanges()
            }
        )

        TimecodeModuleSettingsHost(
            config: configBinding,
            onPersist: { persistChanges() }
        )
    }

    @ViewBuilder func moduleSettings_dawTransport(module: DashboardModuleModel) -> some View {
        let moduleID = module.id

        let configBinding = Binding<DAWTransportModuleConfiguration>(
            get: {
                editableModules.first(where: { $0.id == moduleID })?.dawTransportConfig ?? DAWTransportModuleConfiguration.default()
            },
            set: { newValue in
                guard let idx = editableModules.firstIndex(where: { $0.id == moduleID }) else { return }
                editableModules[idx].dawTransportConfig = newValue
                onUpdateDAWTransportModuleConfig(moduleID, newValue)
                persistChanges()
            }
        )

        DAWTransportModuleSettingsHost(
            config: configBinding,
            onPersist: { persistChanges() }
        )
    }

    @ViewBuilder func moduleSettings_shureWireless(module: DashboardModuleModel) -> some View {
        let moduleID = module.id

        let configBinding = Binding<ShureModuleConfig>(
            get: {
                editableModules.first(where: { $0.id == moduleID })?.shureConfig ?? ShureModuleConfig.default()
            },
            set: { newValue in
                guard let idx = editableModules.firstIndex(where: { $0.id == moduleID }) else { return }
                editableModules[idx].shureConfig = newValue
                onUpdateShureModuleConfig(moduleID, newValue)
                persistChanges()
            }
        )

        ShureModuleSettingsInspector(
            config: configBinding,
            channels: shureChannelDescriptors,
            onPersist: { persistChanges() }
        )
        .onAppear {
            // Seed module-owned config once (migration from tile-level initial values).
            guard let currentIdx = editableModules.firstIndex(where: { $0.id == moduleID }) else { return }
            if editableModules[currentIdx].shureConfig == nil {
                let seeded = ShureModuleConfig.seeded(
                    legacySelection: initialShureSelection,
                    showDeviceName: initialShureShowDeviceName,
                    showChannelName: initialShureShowChannelName,
                    showIPPort: initialShureShowIPPort,
                    showFrequency: initialShureShowFrequency,
                    showBattery: initialShureShowBattery,
                    showRFStrength: initialShureShowRFStrength
                )

                // A one-time migration, not an edit: write it without an undo step (like the
                // ProPresenter/Resolume seeding). Undoing it would only re-seed on appear.
                editableModules[currentIdx].shureConfig = seeded
                if let tileIndex = tab.tiles.firstIndex(where: { $0.id == tileID }),
                   let moduleIndex = tab.tiles[tileIndex].modules?.firstIndex(where: { $0.id == moduleID }) {
                    tab.tiles[tileIndex].modules?[moduleIndex].shureConfig = seeded
                }
                persistChanges()
            }
        }
    }

    @ViewBuilder func moduleSettings_shureOverview(module: DashboardModuleModel) -> some View {
        let moduleID = module.id
        let configBinding = Binding<ShureOverviewModuleConfig>(
            get: {
                editableModules.first(where: { $0.id == moduleID })?.shureOverviewConfig ?? ShureOverviewModuleConfig.default()
            },
            set: { newValue in
                // Write config back into the live dashboard model so the tile
                // re-renders immediately (e.g. displayStyle cards/list switch).
                commitModuleEdit(moduleID, settingsName: "Shure Overview") {
                    $0.shureOverviewConfig = newValue
                }
                persistChanges()
            }
        )

        ShureOverviewModuleSettingsInspector(
            config: configBinding,
            allPersonNames: allPersonNames,
            onPersist: { persistChanges() }
        )
        .onAppear {
            guard let currentIdx = editableModules.firstIndex(where: { $0.id == moduleID }) else { return }
            if editableModules[currentIdx].shureOverviewConfig == nil {
                editableModules[currentIdx].shureOverviewConfig = ShureOverviewModuleConfig.default()
                persistChanges()
            }
        }
    }

    @ViewBuilder func moduleSettings_sennheiserWireless(module: DashboardModuleModel) -> some View {
        if !module.kind.isAvailableInCurrentBuild {
            UnavailableModuleView(
                title: "Sennheiser Wireless",
                message: module.kind.unavailableInCurrentBuildMessage
            )
        } else {
        let moduleID = module.id

        let configBinding = Binding<SennheiserWirelessModuleConfig>(
            get: {
                editableModules.first(where: { $0.id == moduleID })?.sennheiserConfig ?? SennheiserWirelessModuleConfig()
            },
            set: { newValue in
                commitModuleEdit(moduleID, settingsName: "Sennheiser") { $0.sennheiserConfig = newValue }
                persistChanges()
            }
        )

        SennheiserWirelessModuleInspector(config: configBinding)
        }
    }

    @ViewBuilder func moduleSettings_proPresenter(module: DashboardModuleModel) -> some View {
        let moduleID = module.id

        let configBinding = Binding<ProPresenterModuleConfig>(
            get: {
                if let existing = editableModules.first(where: { $0.id == moduleID })?.proPresenterConfig {
                    return existing
                }
                var seeded = ProPresenterModuleConfig()
                seeded.id = moduleID
                return seeded
            },
            set: { newValue in
                guard editableModules.contains(where: { $0.id == moduleID }) else { return }

                // Push live config updates so the module immediately switches endpoints/modes.
                ProPresenterModulePlugin.sharedService.setConfig(moduleID: moduleID, config: newValue)

                // Persist ProPresenter module config back into the dashboard model.
                commitModuleEdit(moduleID, settingsName: "ProPresenter") { $0.proPresenterConfig = newValue }
                persistChanges()
            }
        )

        ProPresenterModuleEditView(moduleID: moduleID, config: configBinding)
            .onAppear {
                // Seed/repair module-owned config once.
                guard let idx = editableModules.firstIndex(where: { $0.id == moduleID }) else { return }

                if editableModules[idx].proPresenterConfig == nil {
                    var seeded = ProPresenterModuleConfig()
                    seeded.id = moduleID
                    var updatedModule = editableModules[idx]
                    updatedModule.proPresenterConfig = seeded
                    editableModules[idx] = updatedModule
                    ProPresenterModulePlugin.sharedService.setConfig(moduleID: moduleID, config: seeded)

                    if let tileIndex = tab.tiles.firstIndex(where: { $0.id == tileID }) {
                        if var tileModules = tab.tiles[tileIndex].modules,
                           let moduleIndex = tileModules.firstIndex(where: { $0.id == moduleID }) {
                            tileModules[moduleIndex].proPresenterConfig = seeded
                            tab.tiles[tileIndex].modules = tileModules
                        }
                    }
                    persistChanges()
                } else if editableModules[idx].proPresenterConfig?.id != moduleID {
                    var updatedModule = editableModules[idx]
                    updatedModule.proPresenterConfig?.id = moduleID
                    editableModules[idx] = updatedModule
                    if let repaired = updatedModule.proPresenterConfig {
                        ProPresenterModulePlugin.sharedService.setConfig(moduleID: moduleID, config: repaired)
                        if let tileIndex = tab.tiles.firstIndex(where: { $0.id == tileID }) {
                            if var tileModules = tab.tiles[tileIndex].modules,
                               let moduleIndex = tileModules.firstIndex(where: { $0.id == moduleID }) {
                                tileModules[moduleIndex].proPresenterConfig = repaired
                                tab.tiles[tileIndex].modules = tileModules
                            }
                        }
                    }
                    persistChanges()
                }
            }
    }

    @ViewBuilder func moduleSettings_rosterPicker(module: DashboardModuleModel) -> some View {
        let moduleID = module.id
        let initialModel = module.rosterPickerModel ?? RosterPickerModuleModel()

        let modelBinding = Binding<RosterPickerModuleModel>(
            get: {
                // Always read from editableModules so the binding reflects the
                // latest persisted state rather than the stale captured value.
                if let latest = editableModules.first(where: { $0.id == moduleID }),
                   case .rosterPicker(let m) = latest.kind {
                    return m
                }
                return initialModel
            },
            set: { newValue in
                guard let idx = editableModules.firstIndex(where: { $0.id == moduleID }) else { return }
                editableModules[idx].kind = .rosterPicker(newValue)
                onUpdateRosterPickerModule(moduleID, newValue)
                persistChanges()
            }
        )

        RosterPickerModuleSettingsView(
            model: modelBinding,
            tab: $tab,
            sharedRosters: sharedRosters,
            onPersist: {
                persistChanges()
            }
        )
    }

    @ViewBuilder func moduleSettings_text(module: DashboardModuleModel) -> some View {
        // Plugin-owned settings UI (lives with the module)
        let initialModel = module.textModel ?? TextModuleModel(
            header: nil,
            content: AttributedString("")
        )

        let modelBinding = Binding<TextModuleModel>(
            get: { module.textModel ?? initialModel },
            set: { newValue in
                if let idx = editableModules.firstIndex(where: { $0.id == module.id }) {
                    editableModules[idx].kind = .text(newValue)
                }
                onUpdateTextModule(module.id, newValue)
                persistChanges()
            }
        )

        TextModuleSettingsView(moduleId: module.id, tab: $tab, model: modelBinding, onPersist: {
            persistChanges()
        })
    }

    @ViewBuilder func moduleSettings_image(module: DashboardModuleModel) -> some View {
        let moduleID = module.id
        let initialModel = module.imageModel ?? ImageModuleModel()

        let modelBinding = Binding<ImageModuleModel>(
            get: {
                if let latest = editableModules.first(where: { $0.id == moduleID }),
                   case .image(let model) = latest.kind {
                    return model
                }
                return initialModel
            },
            set: { newValue in
                guard let idx = editableModules.firstIndex(where: { $0.id == moduleID }) else { return }
                var updatedModule = editableModules[idx]
                updatedModule.kind = .image(newValue)
                editableModules[idx] = updatedModule

                onUpdateImageModule(moduleID, newValue)
                persistChanges()
            }
        )

        ImageModuleSettingsView(model: modelBinding, onPersist: {
            persistChanges()
        })
    }

    @ViewBuilder func moduleSettings_document(module: DashboardModuleModel) -> some View {
        let moduleID = module.id
        let initialModel = module.documentModel ?? DocumentModuleModel()

        let modelBinding = Binding<DocumentModuleModel>(
            get: {
                if let latest = editableModules.first(where: { $0.id == moduleID }),
                   case .document(let model) = latest.kind {
                    return model
                }
                return initialModel
            },
            set: { newValue in
                guard let idx = editableModules.firstIndex(where: { $0.id == moduleID }) else { return }
                var updatedModule = editableModules[idx]
                updatedModule.kind = .document(newValue)
                editableModules[idx] = updatedModule

                onUpdateDocumentModule(moduleID, newValue)
                persistChanges()
            }
        )

        DocumentModuleSettingsView(model: modelBinding, onPersist: {
            persistChanges()
        })
    }

    @ViewBuilder func moduleSettings_ndi(module: DashboardModuleModel) -> some View {
        let moduleID = module.id
        let initialModel = module.ndiModel ?? NDIModuleModel()

        let modelBinding = Binding<NDIModuleModel>(
            get: {
                if let latest = editableModules.first(where: { $0.id == moduleID }),
                   case .ndi(let model) = latest.kind {
                    return model
                }
                return initialModel
            },
            set: { newValue in
                guard let idx = editableModules.firstIndex(where: { $0.id == moduleID }) else { return }
                editableModules[idx].kind = .ndi(newValue)
                onUpdateNDIModule(moduleID, newValue)
                persistChanges()
            }
        )

        NDIModuleSettingsView(model: modelBinding, onPersist: {
            persistChanges()
        })
    }

    @ViewBuilder func moduleSettings_webpage(module: DashboardModuleModel) -> some View {
        let moduleID = module.id
        let initialModel = module.webpageModel ?? WebpageModuleModel()

        let modelBinding = Binding<WebpageModuleModel>(
            get: {
                if let latest = editableModules.first(where: { $0.id == moduleID }),
                   case .webpage(let model) = latest.kind {
                    return model
                }
                return initialModel
            },
            set: { newValue in
                guard let idx = editableModules.firstIndex(where: { $0.id == moduleID }) else { return }
                var updatedModule = editableModules[idx]
                updatedModule.kind = .webpage(newValue)
                editableModules[idx] = updatedModule

                onUpdateWebpageModule(moduleID, newValue)
                persistChanges()
            }
        )

        WebpageModuleSettingsView(model: modelBinding, onPersist: {
            persistChanges()
        })
    }

    @ViewBuilder func moduleSettings_youtubeStreamMonitor(module: DashboardModuleModel) -> some View {
        let moduleID = module.id
        let initialModel = module.youtubeStreamMonitorModel ?? YouTubeStreamMonitorModuleModel()

        let modelBinding = Binding<YouTubeStreamMonitorModuleModel>(
            get: {
                if let latest = editableModules.first(where: { $0.id == moduleID }),
                   case .youtubeStreamMonitor(let model) = latest.kind {
                    return model
                }
                return initialModel
            },
            set: { newValue in
                guard let idx = editableModules.firstIndex(where: { $0.id == moduleID }) else { return }
                var updatedModule = editableModules[idx]
                updatedModule.kind = .youtubeStreamMonitor(newValue)
                editableModules[idx] = updatedModule

                onUpdateYouTubeStreamMonitorModule(moduleID, newValue)
                persistChanges()
            }
        )

        YouTubeStreamMonitorSettingsView(model: modelBinding, onPersist: {
            persistChanges()
        })
    }

    @ViewBuilder func moduleSettings_button(module: DashboardModuleModel) -> some View {
        let initialModel = module.buttonModel ?? ButtonModuleModel()

        let modelBinding = Binding<ButtonModuleModel>(
            get: { module.buttonModel ?? initialModel },
            set: { newValue in
                if let idx = editableModules.firstIndex(where: { $0.id == module.id }) {
                    editableModules[idx].kind = .button(newValue)
                }
                onUpdateButtonModule(module.id, newValue)
                persistChanges()
            }
        )

        VStack(alignment: .leading, spacing: 10) {
            if isButtonLinkedInAutomation(buttonModuleId: modelBinding.wrappedValue.id) {
                HStack(spacing: 6) {
                    Image(systemName: "link")
                        .imageScale(.small)
                    Text("Linked in Automation")
                        .font(.caption)
                        .fontWeight(.semibold)
                }
                .foregroundStyle(Color.orange)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(
                    Capsule(style: .continuous)
                        .fill(Color.orange.opacity(0.12))
                )
                .overlay(
                    Capsule(style: .continuous)
                        .stroke(Color.orange.opacity(0.30), lineWidth: 1)
                )
                .accessibilityLabel("This button is wired to actions in Automation view")
            }

            ButtonModuleSettingsView(model: modelBinding, onPersist: {
                persistChanges()
            })
        }
    }

    @ViewBuilder func moduleSettings_separator(module: DashboardModuleModel) -> some View {
        // Plugin-owned settings UI (lives with the module)
        let initialModel: SeparatorModuleModel = {
            if let latest = editableModules.first(where: { $0.id == module.id }),
               case .separator(let m) = latest.kind {
                return m
            }
            return SeparatorModuleModel()
        }()

        let modelBinding = Binding<SeparatorModuleModel>(
            get: {
                if let latest = editableModules.first(where: { $0.id == module.id }),
                   case .separator(let m) = latest.kind {
                    return m
                }
                return initialModel
            },
            set: { newValue in
                if let idx = editableModules.firstIndex(where: { $0.id == module.id }) {
                    editableModules[idx].kind = .separator(newValue)
                }
                onUpdateSeparator(module.id, newValue)
                persistChanges()
            }
        )

        SeparatorModuleSettingsView(model: modelBinding, onPersist: {
            persistChanges()
        })
    }

    @ViewBuilder func moduleSettings_resolume(module: DashboardModuleModel) -> some View {
        let moduleID = module.id

        let configBinding = Binding<ResolumeModuleConfig>(
            get: {
                if let existing = editableModules.first(where: { $0.id == moduleID })?.resolumeConfig {
                    return existing
                }
                var seeded = ResolumeModuleConfig()
                seeded.id = moduleID
                return seeded
            },
            set: { newValue in
                commitModuleEdit(moduleID, settingsName: "Resolume") { $0.resolumeConfig = newValue }
                persistChanges()
            }
        )

        ResolumeModuleSettingsView(config: configBinding)
            .onAppear {
                guard let idx = editableModules.firstIndex(where: { $0.id == moduleID }) else { return }

                // Seed/repair module-owned config once.
                if editableModules[idx].resolumeConfig == nil {
                    var seeded = ResolumeModuleConfig()
                    seeded.id = moduleID
                    editableModules[idx].resolumeConfig = seeded

                    // Persist back into the dashboard model so it saves/loads.
                    if let tileIndex = tab.tiles.firstIndex(where: { $0.id == tileID }) {
                        if var tileModules = tab.tiles[tileIndex].modules,
                           let moduleIndex = tileModules.firstIndex(where: { $0.id == moduleID }) {
                            tileModules[moduleIndex].resolumeConfig = seeded
                            tab.tiles[tileIndex].modules = tileModules
                        }
                    }

                    persistChanges()
                } else if editableModules[idx].resolumeConfig?.id != moduleID {
                    editableModules[idx].resolumeConfig?.id = moduleID
                    if let repaired = editableModules[idx].resolumeConfig {
                        if let tileIndex = tab.tiles.firstIndex(where: { $0.id == tileID }) {
                            if var tileModules = tab.tiles[tileIndex].modules,
                               let moduleIndex = tileModules.firstIndex(where: { $0.id == moduleID }) {
                                tileModules[moduleIndex].resolumeConfig = repaired
                                tab.tiles[tileIndex].modules = tileModules
                            }
                        }
                    }
                    persistChanges()
                }
            }
    }

    // MARK: - DbReader Section Helpers (split to avoid iOS stack overflow)

    @ViewBuilder private func dbReader_generalSection(
        currentModel: DbReaderModuleModel,
        updateModel: @escaping (DbReaderModuleModel) -> Void
    ) -> some View {
        settingsSection("General") {
            Toggle("Enabled", isOn: Binding(
                get: { currentModel.isEnabled },
                set: { v in var u = currentModel; u.isEnabled = v; updateModel(u) }
            ))
            Toggle("Show title", isOn: Binding(
                get: { currentModel.showsTitle },
                set: { v in var u = currentModel; u.showsTitle = v; updateModel(u) }
            ))
        }
    }

    @ViewBuilder private func dbReader_inputSection(
        currentModel: DbReaderModuleModel,
        updateModel: @escaping (DbReaderModuleModel) -> Void
    ) -> some View {
        settingsSection("Input") {
            audioInputPicker(selection: Binding(
                get: { currentModel.inputID },
                set: { v in var u = currentModel; u.inputID = v; updateModel(u) }
            ))
        }
    }

    @ViewBuilder private func dbReader_weightingSection(
        currentModel: DbReaderModuleModel,
        updateModel: @escaping (DbReaderModuleModel) -> Void
    ) -> some View {
        settingsSection("Weighting") {
            ModuleSettingsRow("Weighting") {
                Picker("Weighting", selection: Binding(
                    get: { currentModel.weighting },
                    set: { v in var u = currentModel; u.weighting = v; updateModel(u) }
                )) {
                    Text("A").tag(DbWeighting.a)
                    Text("C").tag(DbWeighting.c)
                    Text("Z").tag(DbWeighting.z)
                    Text("C-A").tag(DbWeighting.ca)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
            }

            ModuleSettingsRow("Time weighting") {
                Picker("Time weighting", selection: Binding(
                    get: { currentModel.timeWeighting },
                    set: { v in var u = currentModel; u.timeWeighting = v; updateModel(u) }
                )) {
                    Text("Fast").tag(DbTimeWeighting.fast)
                    Text("Slow").tag(DbTimeWeighting.slow)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
            }
            .disabled(currentModel.weighting == .ca)

            if currentModel.weighting == .ca {
                Text("C-A shows Fast and Slow at the same time.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder private func dbReader_averagingSection(
        currentModel: DbReaderModuleModel,
        updateModel: @escaping (DbReaderModuleModel) -> Void
    ) -> some View {
        settingsSection("Averaging") {
            Toggle("Average SPL", isOn: Binding(
                get: { currentModel.averagingEnabled },
                set: { v in var u = currentModel; u.averagingEnabled = v; updateModel(u) }
            ))

            if currentModel.averagingEnabled {
                HStack {
                    Text("Average window")
                    Spacer()
                    DeferredNumberField(value: Binding(
                        get: { currentModel.averagingWindowSeconds },
                        set: { v in var u = currentModel; u.averagingWindowSeconds = v; updateModel(u) }
                    ), formatter: historySecondsFormatter)
                    .frame(width: 80)
                    .multilineTextAlignment(.trailing)
                    Text("sec").foregroundStyle(.secondary)
                }

                HStack(spacing: 8) {
                    Button("1m") { var u = currentModel; u.averagingWindowSeconds = 60; updateModel(u) }
                    Button("5m") { var u = currentModel; u.averagingWindowSeconds = 300; updateModel(u) }
                    Button("10m") { var u = currentModel; u.averagingWindowSeconds = 600; updateModel(u) }
                }
                .buttonStyle(.bordered)
            }
        }
    }

    @ViewBuilder private func dbReader_displayGraphSubsection(
        currentModel: DbReaderModuleModel,
        updateModel: @escaping (DbReaderModuleModel) -> Void
    ) -> some View {
        Toggle("Show SPL value", isOn: Binding(
            get: { currentModel.showMainValue },
            set: { v in var u = currentModel; u.showMainValue = v; updateModel(u) }
        ))

        Toggle("Show graph", isOn: Binding(
            get: { currentModel.showGraph },
            set: { v in var u = currentModel; u.showGraph = v; updateModel(u) }
        ))

        if currentModel.showGraph {
            Toggle("Graph units", isOn: Binding(
                get: { currentModel.showGraphUnits },
                set: { v in var u = currentModel; u.showGraphUnits = v; updateModel(u) }
            ))

            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("Graph height")
                    Spacer()
                    Text("\(Int(round(currentModel.graphHeight))) pt").foregroundStyle(.secondary)
                }
                Slider(value: Binding(
                    get: { currentModel.graphHeight },
                    set: { v in var u = currentModel; u.graphHeight = v; updateModel(u) }
                ), in: 120...300)
            }

            VStack(alignment: .leading, spacing: 6) {
                // The number field beside the slider already shows the value.
                Text("Visible history")
                HStack {
                    Slider(value: Binding(
                        get: { currentModel.historyWindowSeconds },
                        set: { v in var u = currentModel; u.historyWindowSeconds = Double(Int(round(v))); updateModel(u) }
                    ), in: 5...30)
                    DeferredNumberField(value: Binding(
                        get: { currentModel.historyWindowSeconds },
                        set: { v in var u = currentModel; u.historyWindowSeconds = v; updateModel(u) }
                    ), formatter: historySecondsFormatter)
                        .frame(width: 60)
                        .multilineTextAlignment(.trailing)
                    Text("sec").foregroundStyle(.secondary)
                }
            }
        }

        if currentModel.showMainValue {
            Toggle("Show bar meter", isOn: Binding(
                get: { currentModel.showBarMeter },
                set: { v in var u = currentModel; u.showBarMeter = v; updateModel(u) }
            ))
        }
    }

    @ViewBuilder private func dbReader_displaySection(
        currentModel: DbReaderModuleModel,
        updateModel: @escaping (DbReaderModuleModel) -> Void
    ) -> some View {
        settingsSection("Display") {
            dbReader_displayGraphSubsection(currentModel: currentModel, updateModel: updateModel)
        }
    }

    /// The meter's limits and the colours they set, in one section. C-A's limits drive the
    /// on-tile range indicator even with colours off, so they show whenever C-A is chosen.
    @ViewBuilder private func dbReader_limitsSection(
        currentModel: DbReaderModuleModel,
        updateModel: @escaping (DbReaderModuleModel) -> Void
    ) -> some View {
        let isCA = currentModel.weighting == .ca
        settingsSection("Limits") {
            if isCA {
                HStack {
                    Text("Upper limit"); Spacer()
                    DeferredNumberField("12", value: Binding(
                        get: { currentModel.caUpperLimit },
                        set: { v in var u = currentModel; u.caUpperLimit = max(u.caLowerLimit + 0.5, v); updateModel(u) }
                    ), format: .number)
                    .frame(width: 60).multilineTextAlignment(.trailing).textFieldStyle(.roundedBorder)
                    Text("dB").foregroundStyle(.secondary)
                }
                HStack {
                    Text("Lower limit"); Spacer()
                    DeferredNumberField("8", value: Binding(
                        get: { currentModel.caLowerLimit },
                        set: { v in var u = currentModel; u.caLowerLimit = min(u.caUpperLimit - 0.5, max(0, v)); updateModel(u) }
                    ), format: .number)
                    .frame(width: 60).multilineTextAlignment(.trailing).textFieldStyle(.roundedBorder)
                    Text("dB").foregroundStyle(.secondary)
                }
            }

            Toggle("Color by limits", isOn: Binding(
                get: { currentModel.limitColorEnabled },
                set: { v in var u = currentModel; u.limitColorEnabled = v; updateModel(u) }
            ))

            if currentModel.limitColorEnabled {
                Toggle("Show warning text", isOn: Binding(
                    get: { currentModel.showsLimitText },
                    set: { v in var u = currentModel; u.showsLimitText = v; updateModel(u) }
                ))
                .help(isCA
                      ? "Off shows only the symbol, without “Out of Range” or “At Limit”."
                      : "Off shows only the symbol, without “Over Limit” or “Near Limit”.")

                if !isCA {
                    HStack {
                        Text("Warning"); Spacer()
                        TextField("", text: $dbReaderLimitWarningText)
                            .frame(width: 60).multilineTextAlignment(.trailing).textFieldStyle(.roundedBorder)
                            .onChange(of: dbReaderLimitWarningText) { _, newValue in
                                guard let value = Double(newValue) else { return }
                                let clamped = min(max(value, -120), 200)
                                var u = currentModel; u.limitWarningDb = min(clamped, u.limitAlertDb); updateModel(u)
                            }
                            .onSubmit {
                                if let value = Double(dbReaderLimitWarningText) {
                                    dbReaderLimitWarningText = String(format: "%.1f", min(max(value, -120), 200))
                                }
                            }
                        Text("dB").foregroundStyle(.secondary)
                    }
                    HStack {
                        Text("Alert"); Spacer()
                        TextField("", text: $dbReaderLimitAlertText)
                            .frame(width: 60).multilineTextAlignment(.trailing).textFieldStyle(.roundedBorder)
                            .onChange(of: dbReaderLimitAlertText) { _, newValue in
                                guard let value = Double(newValue) else { return }
                                let clamped = min(max(value, -120), 200)
                                var u = currentModel; u.limitAlertDb = max(clamped, u.limitWarningDb); updateModel(u)
                            }
                            .onSubmit {
                                if let value = Double(dbReaderLimitAlertText) {
                                    dbReaderLimitAlertText = String(format: "%.1f", min(max(value, -120), 200))
                                }
                            }
                        Text("dB").foregroundStyle(.secondary)
                    }
                }

                HStack {
                    Text(isCA ? "Safe color" : "Normal color"); Spacer()
                    ColorPicker(isCA ? "Safe color" : "Normal color", selection: Binding(
                        get: { currentModel.limitColorNormal.swiftUIColor },
                        set: { v in var u = currentModel; u.limitColorNormal = CodableColor(v); updateModel(u) }
                    )).labelsHidden()
                }
                HStack {
                    Text(isCA ? "Limit color" : "Warning color"); Spacer()
                    ColorPicker(isCA ? "Limit color" : "Warning color", selection: Binding(
                        get: { currentModel.limitColorWarning.swiftUIColor },
                        set: { v in var u = currentModel; u.limitColorWarning = CodableColor(v); updateModel(u) }
                    )).labelsHidden()
                }
                HStack {
                    Text(isCA ? "Out of range color" : "Alert color"); Spacer()
                    ColorPicker(isCA ? "Out of range color" : "Alert color", selection: Binding(
                        get: { currentModel.limitColorAlert.swiftUIColor },
                        set: { v in var u = currentModel; u.limitColorAlert = CodableColor(v); updateModel(u) }
                    )).labelsHidden()
                }
            }
        }
    }

    @ViewBuilder private func dbReader_advancedSection(
        currentModel: DbReaderModuleModel,
        updateModel: @escaping (DbReaderModuleModel) -> Void
    ) -> some View {
        ModuleSettingsAdvancedSection(footnote: "The history buffer is kept for exporting and peak hold.") {
            ModuleSettingsNumberRow(
                "Publish rate",
                value: Binding(
                    get: { Int(round(currentModel.publishHz)) },
                    set: { v in var u = currentModel; u.publishHz = Double(v); updateModel(u) }
                ),
                in: 1...20,
                unit: "Hz"
            )
            ModuleSettingsDurationRow(
                "History buffer",
                seconds: Binding(
                    get: { Int(round(currentModel.historyMaxSeconds)) },
                    set: { v in var u = currentModel; u.historyMaxSeconds = Double(v); updateModel(u) }
                ),
                in: 60...1800,
                step: 60
            )
        }
    }

    @ViewBuilder func moduleSettings_dbReader(module: DashboardModuleModel) -> some View {
        let moduleID = module.id
        let currentModel: DbReaderModuleModel = {
            if let latest = editableModules.first(where: { $0.id == moduleID }),
               case .dbReader(let model) = latest.kind {
                return model
            }
            if case .dbReader(let model) = module.kind { return model }
            return DbReaderModuleModel()
        }()
        let updateModel: (DbReaderModuleModel) -> Void = { updated in
            commitModuleEdit(moduleID, settingsName: "SPL Meter") { $0.kind = .dbReader(updated) }
            persistChanges()
        }
        let dbReaderController = DbReaderControllerStore.shared.controller(moduleId: moduleID, tileId: tileID, settings: currentModel)

        VStack(alignment: .leading, spacing: 12) {
            dbReader_generalSection(currentModel: currentModel, updateModel: updateModel)
            dbReader_inputSection(currentModel: currentModel, updateModel: updateModel)
            dbReader_weightingSection(currentModel: currentModel, updateModel: updateModel)
            dbReader_averagingSection(currentModel: currentModel, updateModel: updateModel)
            dbReader_displaySection(currentModel: currentModel, updateModel: updateModel)
            dbReader_limitsSection(currentModel: currentModel, updateModel: updateModel)
            dbReader_advancedSection(currentModel: currentModel, updateModel: updateModel)
            // Export and its column options are in the tile's ellipsis menu.
        }
        .onAppear {
            if dbReaderLimitWarningText.isEmpty {
                dbReaderLimitWarningText = String(format: "%.1f", currentModel.limitWarningDb)
            }
            if dbReaderLimitAlertText.isEmpty {
                dbReaderLimitAlertText = String(format: "%.1f", currentModel.limitAlertDb)
            }
            dbReaderController.updateSettings(currentModel)
            dbReaderController.setPreviewActive(false)
        }
        .onChange(of: currentModel.inputID) { _, _ in dbReaderController.updateSettings(currentModel) }
        .onChange(of: currentModel.isEnabled) { _, _ in dbReaderController.updateSettings(currentModel) }
        .onDisappear { dbReaderController.setPreviewActive(false) }
    }

    /// Calibration offset (dB) of an audio input, 0 if none/unknown.
    func audioCalibrationOffset(for inputID: UUID?) -> Double {
        inputID.flatMap { AudioInputsConfigStore.shared.input(for: $0)?.calibrationOffsetDb } ?? 0
    }

    // MARK: - RTA Module Settings

    @ViewBuilder func moduleSettings_rta(module: DashboardModuleModel) -> some View {
        let moduleID = module.id
        let currentModel: RTAModuleModel = {
            if let latest = editableModules.first(where: { $0.id == moduleID }),
               case .rta(let m) = latest.kind { return m }
            if case .rta(let m) = module.kind { return m }
            return RTAModuleModel()
        }()
        let update: (RTAModuleModel) -> Void = { updated in
            commitModuleEdit(moduleID, settingsName: "RTA") { $0.kind = .rta(updated) }
            persistChanges()
        }

        VStack(alignment: .leading, spacing: 12) {
            // General
            settingsSection("General") {
                Toggle("Enabled", isOn: Binding(
                    get: { currentModel.isEnabled },
                    set: { v in var u = currentModel; u.isEnabled = v; update(u) }
                ))
            }
            // Input
            settingsSection("Input") {
                audioInputPicker(selection: Binding(
                    get: { currentModel.inputID },
                    set: { v in
                        var u = currentModel
                        u.inputID = v
                        if let v { u.additionalInputIDs.removeAll { $0 == v } }
                        update(u)
                    }
                ))
            }
            // Additional Sources (overlaid as colored traces)
            if AudioInputsConfigStore.shared.inputs.count > 1 {
                settingsSection("Additional sources") {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(AudioInputsConfigStore.shared.inputs.filter { $0.id != currentModel.inputID }) { input in
                            Toggle(isOn: Binding(
                                get: { currentModel.additionalInputIDs.contains(input.id) },
                                set: { isOn in
                                    var u = currentModel
                                    if isOn {
                                        if !u.additionalInputIDs.contains(input.id) { u.additionalInputIDs.append(input.id) }
                                    } else {
                                        u.additionalInputIDs.removeAll { $0 == input.id }
                                        u.hiddenSourceIDs.remove(input.id)
                                    }
                                    update(u)
                                }
                            )) {
                                HStack { Circle().fill(input.color.swiftUIColor).frame(width: 8, height: 8); Text(input.name) }
                            }
                        }
                        Text("Toggle visibility of active sources from the legend on the RTA in Live Mode.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            // Resolution
            settingsSection("Resolution") {
                ModuleSettingsRow("Resolution") {
                    Picker("Resolution", selection: Binding(
                        get: { currentModel.bandResolution },
                        set: { v in var u = currentModel; u.bandResolution = v; update(u) }
                    )) {
                        ForEach(RTABandResolution.allCases, id: \.self) { res in
                            Text(res.displayTitle).tag(res)
                        }
                    }
                    .pickerStyle(.menu)
                    .labelsHidden()
                }
            }
            // Display
            settingsSection("Display") {
                ModuleSettingsRow("Style") {
                    Picker("Style", selection: Binding(
                        get: { currentModel.displayMode },
                        set: { v in var u = currentModel; u.displayMode = v; update(u) }
                    )) {
                        ForEach(RTADisplayMode.allCases, id: \.self) { Text($0.displayTitle).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                }

                ModuleSettingsRow("Smoothing") {
                    Picker("Smoothing", selection: Binding(
                        get: { currentModel.timeSmoothing },
                        set: { v in var u = currentModel; u.timeSmoothing = v; update(u) }
                    )) {
                        Text("Fast").tag(RTATimeSmoothing.fast)
                        Text("Slow").tag(RTATimeSmoothing.slow)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                }
                Toggle("Peak hold", isOn: Binding(
                    get: { currentModel.showPeakHold },
                    set: { v in var u = currentModel; u.showPeakHold = v; update(u) }
                ))
                if currentModel.showPeakHold {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text("Peak fall rate")
                            Spacer()
                            Text("\(Int(currentModel.peakHoldDecayDbPerSec)) dB/s")
                                .foregroundStyle(.secondary)
                                .monospacedDigit()
                        }
                        Slider(
                            value: Binding(
                                get: { currentModel.peakHoldDecayDbPerSec },
                                set: { v in var u = currentModel; u.peakHoldDecayDbPerSec = v.rounded(); update(u) }
                            ),
                            in: 2...60
                        )
                    }
                }
                Toggle("Frequency axis", isOn: Binding(
                    get: { currentModel.showFrequencyAxis },
                    set: { v in var u = currentModel; u.showFrequencyAxis = v; update(u) }
                ))
                Toggle("dB axis", isOn: Binding(
                    get: { currentModel.showDBAxis },
                    set: { v in var u = currentModel; u.showDBAxis = v; update(u) }
                ))
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text("Opacity")
                        Spacer()
                        Text("\(Int(currentModel.opacity * 100))%")
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }
                    Slider(
                        value: Binding(
                            get: { currentModel.opacity },
                            set: { v in var u = currentModel; u.opacity = v; update(u) }
                        ),
                        in: 0.1...1.0
                    )
                }
            }
            // Level scale and weighting
            let rtaCal = audioCalibrationOffset(for: currentModel.inputID)
            let rtaShift = currentModel.levelScale == .calibrated ? rtaCal : 0
            settingsSection("Levels") {
                ModuleSettingsRow("Scale") {
                    Picker("Scale", selection: Binding(
                        get: { currentModel.levelScale },
                        set: { v in
                            guard v != currentModel.levelScale else { return }
                            // Keep the same picture framed: move the range and alert thresholds
                            // by the input's calibration offset.
                            var u = currentModel
                            let delta = v == .calibrated ? rtaCal : -rtaCal
                            u.levelScale = v
                            u.dBRangeLow += delta; u.dBRangeHigh += delta
                            u.limitWarningDb += delta; u.limitAlertDb += delta
                            update(u)
                        }
                    )) {
                        ForEach(AudioLevelScale.allCases, id: \.self) { Text($0.displayName).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                }
                ModuleSettingsRow("Weighting") {
                    Picker("Weighting", selection: Binding(
                        get: { currentModel.weighting },
                        set: { v in var u = currentModel; u.weighting = v; update(u) }
                    )) {
                        Text("A").tag(DbWeighting.a)
                        Text("C").tag(DbWeighting.c)
                        Text("Z").tag(DbWeighting.z)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                }
                if currentModel.levelScale == .calibrated && rtaCal == 0 {
                    Text("This input isn't calibrated yet, so dB SPL equals dBFS. Calibrate it in Settings › Audio.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            // Level Range (threshold controls)
            settingsSection("Level range") {
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text("Noise floor")
                        Spacer()
                        Text("\(Int(currentModel.dBRangeLow)) \(currentModel.levelScale.unitLabel)")
                            .foregroundStyle(.secondary).monospacedDigit()
                    }
                    Slider(
                        value: Binding(
                            get: { currentModel.dBRangeLow },
                            set: { v in var u = currentModel; u.dBRangeLow = v; update(u) }
                        ),
                        in: (-120 + rtaShift)...(-20 + rtaShift)
                    )
                }
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text("Ceiling")
                        Spacer()
                        Text("\(Int(currentModel.dBRangeHigh)) \(currentModel.levelScale.unitLabel)")
                            .foregroundStyle(.secondary).monospacedDigit()
                    }
                    Slider(
                        value: Binding(
                            get: { currentModel.dBRangeHigh },
                            set: { v in var u = currentModel; u.dBRangeHigh = v; update(u) }
                        ),
                        // RTA band energy sums multiple FFT bins, so it can read well above
                        // 0 dBFS even when no single bin is clipping — allow gaining down further.
                        in: (-40 + rtaShift)...(30 + rtaShift)
                    )
                }
            }
        }
    }

    // MARK: - Spectrograph Module Settings

    @ViewBuilder func moduleSettings_spectrograph(module: DashboardModuleModel) -> some View {
        let moduleID = module.id
        let currentModel: SpectrogramModuleModel = {
            if let latest = editableModules.first(where: { $0.id == moduleID }),
               case .spectrograph(let m) = latest.kind { return m }
            if case .spectrograph(let m) = module.kind { return m }
            return SpectrogramModuleModel()
        }()
        let update: (SpectrogramModuleModel) -> Void = { updated in
            commitModuleEdit(moduleID, settingsName: "Spectrograph") { $0.kind = .spectrograph(updated) }
            persistChanges()
        }

        VStack(alignment: .leading, spacing: 12) {
            // General
            settingsSection("General") {
                Toggle("Enabled", isOn: Binding(
                    get: { currentModel.isEnabled },
                    set: { v in var u = currentModel; u.isEnabled = v; update(u) }
                ))
            }
            // Input
            settingsSection("Input") {
                let linkedRTA: RTAModuleModel? = tab.tiles
                    .flatMap { $0.modules ?? [] }
                    .compactMap { module -> RTAModuleModel? in
                        if case .rta(let m) = module.kind { return m }
                        return nil
                    }
                    .first

                Toggle("Link to RTA in this tab", isOn: Binding(
                    get: { currentModel.linkToRTA },
                    set: { v in var u = currentModel; u.linkToRTA = v; update(u) }
                ))

                if currentModel.linkToRTA {
                    if let linkedRTA {
                        let name = linkedRTA.inputID.flatMap { AudioInputsConfigStore.shared.input(for: $0)?.name } ?? "None"
                        Text("Following the RTA's source (\(name)) and level range.")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    } else {
                        Text("No RTA module found in this tab — add one to link.")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                } else {
                    audioInputPicker(selection: Binding(
                        get: { currentModel.inputID },
                        set: { v in var u = currentModel; u.inputID = v; update(u) }
                    ))
                }
            }
            // Display
            settingsSection("Display") {
                Toggle("Frequency axis", isOn: Binding(
                    get: { currentModel.showFrequencyAxis },
                    set: { v in var u = currentModel; u.showFrequencyAxis = v; update(u) }
                ))
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text("Opacity")
                        Spacer()
                        Text("\(Int(currentModel.opacity * 100))%")
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }
                    Slider(
                        value: Binding(
                            get: { currentModel.opacity },
                            set: { v in var u = currentModel; u.opacity = v; update(u) }
                        ),
                        in: 0.1...1.0
                    )
                }
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text("Scroll speed")
                        Spacer()
                        Text("\(Int(currentModel.scrollRate)) rows/s")
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }
                    Slider(
                        value: Binding(
                            get: { currentModel.scrollRate },
                            set: { v in var u = currentModel; u.scrollRate = v.rounded(); update(u) }
                        ),
                        in: 1...60
                    )
                }
            }
            // Level Range (threshold controls)
            if !currentModel.linkToRTA {
                let specCal = audioCalibrationOffset(for: currentModel.inputID)
                let specShift = currentModel.levelScale == .calibrated ? specCal : 0
                settingsSection("Level range") {
                    ModuleSettingsRow("Scale") {
                        Picker("Scale", selection: Binding(
                            get: { currentModel.levelScale },
                            set: { v in
                                guard v != currentModel.levelScale else { return }
                                var u = currentModel
                                let delta = v == .calibrated ? specCal : -specCal
                                u.levelScale = v
                                u.dBRangeLow += delta; u.dBRangeHigh += delta
                                update(u)
                            }
                        )) {
                            ForEach(AudioLevelScale.allCases, id: \.self) { Text($0.displayName).tag($0) }
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text("Noise floor")
                            Spacer()
                            Text("\(Int(currentModel.dBRangeLow)) \(currentModel.levelScale.unitLabel)")
                                .foregroundStyle(.secondary).monospacedDigit()
                        }
                        Slider(
                            value: Binding(
                                get: { currentModel.dBRangeLow },
                                set: { v in var u = currentModel; u.dBRangeLow = v; update(u) }
                            ),
                            in: (-120 + specShift)...(-20 + specShift)
                        )
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text("Ceiling")
                            Spacer()
                            Text("\(Int(currentModel.dBRangeHigh)) \(currentModel.levelScale.unitLabel)")
                                .foregroundStyle(.secondary).monospacedDigit()
                        }
                        Slider(
                            value: Binding(
                                get: { currentModel.dBRangeHigh },
                                set: { v in var u = currentModel; u.dBRangeHigh = v; update(u) }
                            ),
                            in: (-40 + specShift)...(0 + specShift)
                        )
                    }
                }
            }
            // Color Map
            settingsSection("Color map") {
                ModuleSettingsRow("Preset") {
                    Picker("Preset", selection: Binding(
                        get: { currentModel.colorMap.preset },
                        set: { v in var u = currentModel; u.colorMap = SpectrogramColorMap(preset: v, customStops: []); update(u) }
                    )) {
                        Text("Fire Plasma").tag(SpectrogramPreset.firePlasma)
                        Text("Green Phosphor").tag(SpectrogramPreset.greenPhosphor)
                        Text("Purple Glow").tag(SpectrogramPreset.purpleGlow)
                        Text("Amber").tag(SpectrogramPreset.amber)
                    }
                    .pickerStyle(.menu)
                    .labelsHidden()
                }
            }
        }
    }

    // MARK: - LiveTranscription Section Helpers (split to avoid iOS stack overflow)

    private struct LiveTranscriptionSourceContext {
        var currentModel: LiveTranscriptionModuleModel
        var updateModel: (LiveTranscriptionModuleModel) -> Void
        var makeSource: (Int) -> LiveTranscriptionSourceConfig
        var configuredSourceLimit: Int?
        var dashboardTranscriptionInputLimit: Int
        var enabledSourcesOnDashboard: Int
        var tileID: UUID
    }

    /// One input on the tile: its transcript colour, name and on switch on one line, what it
    /// listens to underneath, then the name it goes by in the transcript.
    @ViewBuilder private func liveTranscription_globalSourceRow(
        idx: Int,
        ctx: LiveTranscriptionSourceContext
    ) -> some View {
        let source = ctx.currentModel.sources[idx]
        let inputStore = TranscriptionInputsConfigStore.shared
        let linkedInput = source.transInputID.flatMap(inputStore.input(for:))
        // The input whose settings the transcript actually uses, which for an unlinked source
        // is the one on the same device and channel.
        let resolvedInput = inputStore.effectiveInput(for: source)
        let sourceCanBeEnabled = source.isEnabled || ctx.enabledSourcesOnDashboard < ctx.dashboardTranscriptionInputLimit
        let inputName = resolvedInput?.name ?? (source.displayName.isEmpty ? "Unknown input" : source.displayName)
        let detail: String? = resolvedInput.map { resolved in
            let deviceName = audioInputDeviceCache.devices.first(where: { $0.uid == resolved.deviceUID })?.name
                ?? resolved.deviceUID ?? "Default input"
            return "\(deviceName) · ch \(resolved.channelIndex + 1) · \(resolved.autoGainEnabled ? "Auto-gain" : "Fixed gain") · \(resolved.enginePreference.rawValue.capitalized)"
        }

        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                ColorPicker("Transcript color for \(inputName)", selection: Binding(
                    get: { ctx.currentModel.sources.indices.contains(idx) ? ctx.currentModel.sources[idx].color.swiftUIColor : .white },
                    set: { v in
                        var updated = ctx.currentModel
                        guard updated.sources.indices.contains(idx) else { return }
                        updated.sources[idx].color = CodableColor(v)
                        ctx.updateModel(updated)
                    }
                ))
                .labelsHidden()
                .fixedSize()
                .help("Transcript color")

                VStack(alignment: .leading, spacing: 1) {
                    Text(inputName)
                        .fontWeight(.medium)
                        .foregroundStyle(resolvedInput == nil ? .secondary : .primary)
                        .lineLimit(1)
                    if let detail {
                        Text(detail)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                }

                Spacer(minLength: 8)

                if ctx.currentModel.sources.count > 1 {
                    Button(role: .destructive) {
                        var updated = ctx.currentModel
                        guard updated.sources.indices.contains(idx) else { return }
                        updated.sources.remove(at: idx)
                        ctx.updateModel(updated)
                    } label: { Image(systemName: "trash") }
                    .buttonStyle(.borderless)
                    .help("Remove from this tile")
                    .accessibilityLabel("Remove \(inputName) from this tile")
                }

                Toggle("Transcribe \(inputName)", isOn: Binding(
                    get: { ctx.currentModel.sources.indices.contains(idx) ? ctx.currentModel.sources[idx].isEnabled : false },
                    set: { newValue in
                        var updated = ctx.currentModel
                        guard updated.sources.indices.contains(idx) else { return }
                        if newValue && !updated.sources[idx].isEnabled {
                            let otherEnabled = enabledLiveTranscriptionSourceCount(excludingTileId: ctx.tileID)
                            let thisEnabled = updated.sources.filter(\.isEnabled).count
                            guard otherEnabled + thisEnabled < ctx.dashboardTranscriptionInputLimit else { return }
                        }
                        updated.sources[idx].isEnabled = newValue
                        ctx.updateModel(updated)
                    }
                ))
                // A plain switch: the section's row style would draw the label beside it.
                .toggleStyle(.switch)
                .labelsHidden()
                .disabled(!sourceCanBeEnabled)
            }

            ModuleSettingsTextFieldRow("Name in transcript", text: Binding(
                get: { ctx.currentModel.sources.indices.contains(idx) ? (ctx.currentModel.sources[idx].channelName ?? "") : "" },
                set: { v in
                    var updated = ctx.currentModel
                    guard updated.sources.indices.contains(idx) else { return }
                    updated.sources[idx].channelName = v.isEmpty ? nil : v
                    ctx.updateModel(updated)
                }
            ), prompt: inputName)

            // Only means something while the tile also listens outside Live mode.
            if ctx.currentModel.listensOutsideLiveMode {
                Toggle("Only in Live mode", isOn: Binding(
                    get: { ctx.currentModel.sources.indices.contains(idx) ? ctx.currentModel.sources[idx].isLiveModeOnly : false },
                    set: { v in
                        var updated = ctx.currentModel
                        guard updated.sources.indices.contains(idx) else { return }
                        updated.sources[idx].isLiveModeOnly = v
                        ctx.updateModel(updated)
                    }
                ))
            }

            if linkedInput == nil {
                liveTranscription_unlinkedSourceStatus(idx: idx, matchedInput: resolvedInput, ctx: ctx)
            }
        }
    }

    /// Shown for a source with no linked transcription input. Such a source still transcribes
    /// from its own device and channel, but only an input's profanity and word filters apply,
    /// and the row otherwise looks like a linked one.
    @ViewBuilder private func liveTranscription_unlinkedSourceStatus(
        idx: Int,
        matchedInput: TranscriptionInputConfig?,
        ctx: LiveTranscriptionSourceContext
    ) -> some View {
        let inputStore = TranscriptionInputsConfigStore.shared
        if let matched = matchedInput {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text("Not linked. Using \(matched.name), the input on the same device and channel.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                Button("Link") { liveTranscription_link(idx: idx, to: matched.id, ctx: ctx) }
                    .controlSize(.small)
            }
        } else {
            VStack(alignment: .leading, spacing: 6) {
                Label {
                    Text(ctx.currentModel.profanity.mode == .off
                         ? "Not linked to a transcription input, so no profanity or word filters apply."
                         : "Not linked to a transcription input. Only this tile's older profanity setting applies; word filters don't.")
                        .fixedSize(horizontal: false, vertical: true)
                } icon: {
                    Image(systemName: "exclamationmark.triangle.fill")
                }
                .font(.caption)
                .foregroundStyle(.orange)

                HStack(spacing: 8) {
                    if !inputStore.inputs.isEmpty {
                        Menu("Link to input") {
                            ForEach(inputStore.inputs) { input in
                                Button(input.name) { liveTranscription_link(idx: idx, to: input.id, ctx: ctx) }
                            }
                        }
                        .fixedSize()
                    }
                    Button("Create input from this source") {
                        liveTranscription_createInput(fromSourceAt: idx, ctx: ctx)
                    }
                }
                .controlSize(.small)
            }
        }
    }

    private func liveTranscription_link(idx: Int, to inputID: UUID, ctx: LiveTranscriptionSourceContext) {
        var updated = ctx.currentModel
        guard updated.sources.indices.contains(idx) else { return }
        updated.sources[idx].transInputID = inputID
        ctx.updateModel(updated)
    }

    /// A new input for the source's device and channel, carrying the tile's own profanity
    /// setting so linking doesn't switch filtering off.
    private func liveTranscription_createInput(fromSourceAt idx: Int, ctx: LiveTranscriptionSourceContext) {
        guard ctx.currentModel.sources.indices.contains(idx) else { return }
        let source = ctx.currentModel.sources[idx]
        let input = TranscriptionInputConfig(
            name: source.transcriptDisplayName,
            deviceUID: source.deviceUID,
            channelIndex: source.channelIndex,
            color: source.color,
            profanitySettings: ctx.currentModel.profanity
        )
        TranscriptionInputsConfigStore.shared.inputs.append(input)
        liveTranscription_link(idx: idx, to: input.id, ctx: ctx)
    }

    /// How much transcript the tile keeps. Off, it keeps every line until cleared; on, the
    /// oldest lines go once any limit is reached (0 turns that limit off).
    @ViewBuilder private func liveTranscription_historySection(
        currentModel: LiveTranscriptionModuleModel,
        updateModel: @escaping (LiveTranscriptionModuleModel) -> Void
    ) -> some View {
        let limitsOn = currentModel.retention.limitsEnabled == true
        settingsSection(
            "History",
            footnote: limitsOn
                ? "The oldest lines are dropped once any limit is reached. Set a limit to 0 to turn it off."
                : "The transcript keeps every line until you clear it."
        ) {
            Toggle("Limit transcript history", isOn: LiveTranscriptionRetentionBindings.limitsEnabled(
                get: { currentModel.retention.limitsEnabled },
                set: { v in var u = currentModel; u.retention.limitsEnabled = v; updateModel(u) }
            ))
            if limitsOn {
                ModuleSettingsNumberRow("Keep the last", value: LiveTranscriptionRetentionBindings.maxMinutes(
                    get: { currentModel.retention.maxMinutes },
                    set: { v in var u = currentModel; u.retention.maxMinutes = v; updateModel(u) }
                ), in: 0...240, unit: "min")
                ModuleSettingsNumberRow("Most lines", value: LiveTranscriptionRetentionBindings.maxEntries(
                    get: { currentModel.retention.maxEntries },
                    set: { v in var u = currentModel; u.retention.maxEntries = v; updateModel(u) }
                ), in: 0...5000, step: 50)
                ModuleSettingsNumberRow("Most characters", value: LiveTranscriptionRetentionBindings.maxCharacters(
                    get: { currentModel.retention.maxCharacters },
                    set: { v in var u = currentModel; u.retention.maxCharacters = v; updateModel(u) }
                ), in: 0...200_000, step: 1000)
            }
        }
    }

    /// The inputs this tile transcribes, one block each, then Add input and a link to the
    /// shared transcription inputs. The dashboard-wide count sits in the footnote.
    @ViewBuilder private func liveTranscription_sourcesSection(ctx: LiveTranscriptionSourceContext) -> some View {
        settingsSection("Inputs", footnote: liveTranscription_inputsFootnote(ctx: ctx)) {
            // Identity is the source's stable UUID, not its array position — `idx` is
            // re-resolved per source.id so a mid-list deletion can't cause a later row
            // to inherit an earlier row's SwiftUI identity/state.
            ForEach(ctx.currentModel.sources, id: \.id) { source in
                if let idx = ctx.currentModel.sources.firstIndex(where: { $0.id == source.id }) {
                    if idx > 0 { Divider() }
                    liveTranscription_globalSourceRow(idx: idx, ctx: ctx)
                }
            }

            HStack(spacing: 12) {
                Menu {
                    let globalInputs = TranscriptionInputsConfigStore.shared.inputs
                    let assignedIDs = Set(ctx.currentModel.sources.compactMap(\.transInputID))
                    ForEach(globalInputs.filter { !assignedIDs.contains($0.id) }) { globalInput in
                        Button(globalInput.name) {
                            var updated = ctx.currentModel
                            var newSource = ctx.makeSource(updated.sources.count)
                            newSource.transInputID = globalInput.id
                            newSource.displayName = globalInput.name
                            // No override, so the transcript follows the input's name.
                            newSource.channelName = nil
                            newSource.deviceUID = globalInput.deviceUID
                            newSource.channelIndex = globalInput.channelIndex
                            newSource.color = globalInput.color
                            updated.sources.append(newSource)
                            ctx.updateModel(updated)
                        }
                    }
                    Divider()
                    Button("New input…") {
                        NotificationCenter.default.post(name: .showTranscriptionInputsConfigRequested, object: nil)
                    }
                } label: {
                    Label("Add input", systemImage: "plus")
                }
                #if os(macOS)
                .menuStyle(.borderlessButton)
                #endif
                .menuIndicator(.hidden)
                .fixedSize()
                .disabled(ctx.configuredSourceLimit.map { ctx.currentModel.sources.count >= $0 } ?? false)

                Spacer(minLength: 0)

                Button("Edit transcription inputs…") {
                    NotificationCenter.default.post(name: .showTranscriptionInputsConfigRequested, object: nil)
                }
                .dashboardLinkButtonStyle()
            }
        }
    }

    /// How many inputs are on across the dashboard, and what to do at the limit.
    private func liveTranscription_inputsFootnote(ctx: LiveTranscriptionSourceContext) -> String {
        let on = ctx.enabledSourcesOnDashboard
        let limit = ctx.dashboardTranscriptionInputLimit
        if on >= limit {
            return "All \(limit) inputs this dashboard allows are on. Turn one off on another tile to turn on more here."
        }
        #if os(macOS)
        return "Inputs on across this dashboard: \(on) of \(limit). Several can share one transcript; more than 2 at once may slow it down."
        #else
        return "Inputs on across this dashboard: \(on) of \(limit). On iPad a tile transcribes one input."
        #endif
    }

    @ViewBuilder func moduleSettings_liveTranscription(module: DashboardModuleModel) -> some View {
        let moduleID = module.id
        let dashboardTranscriptionInputLimit = TranscriptionInputsConfigStore.dashboardEnabledSourceLimit
        #if os(macOS)
        let configuredSourceLimit: Int? = nil
        #else
        let configuredSourceLimit: Int? = 1
        #endif
        let currentModel: LiveTranscriptionModuleModel = {
            if let latest = editableModules.first(where: { $0.id == moduleID }),
               case .liveTranscription(let model) = latest.kind {
                return model
            }
            if case .liveTranscription(let model) = module.kind { return model }
            return LiveTranscriptionModuleModel()
        }()
        let makeSource: (Int) -> LiveTranscriptionSourceConfig = { index in
            let palette: [Color] = [.cyan, .green, .orange, .yellow]
            let color = palette[index % palette.count]
            let displayIndex = index + 1
            return LiveTranscriptionSourceConfig(
                kind: .microphone,
                displayName: displayIndex == 1 ? "Microphone" : "Microphone \(displayIndex)",
                channelName: displayIndex == 1 ? "Microphone" : "Microphone \(displayIndex)",
                deviceUID: nil,
                channelIndex: 0,
                color: CodableColor(color),
                isEnabled: true
            )
        }
        let updateModel: (LiveTranscriptionModuleModel) -> Void = { updated in
            var normalized = updated
            if normalized.sources.isEmpty { normalized.sources = [makeSource(0)] }
            if let limit = configuredSourceLimit, normalized.sources.count > limit {
                normalized.sources = Array(normalized.sources.prefix(limit))
            }
            commitModuleEdit(moduleID, settingsName: "Live Transcription") {
                $0.kind = .liveTranscription(normalized)
            }
            persistChanges()
        }
        let enabledSourcesOnOtherTiles = enabledLiveTranscriptionSourceCount(excludingTileId: tileID)
        let enabledSourcesOnThisTile = currentModel.sources.filter(\.isEnabled).count
        let enabledSourcesOnDashboard = enabledSourcesOnOtherTiles + enabledSourcesOnThisTile
        let ctx = LiveTranscriptionSourceContext(
            currentModel: currentModel,
            updateModel: updateModel,
            makeSource: makeSource,
            configuredSourceLimit: configuredSourceLimit,
            dashboardTranscriptionInputLimit: dashboardTranscriptionInputLimit,
            enabledSourcesOnDashboard: enabledSourcesOnDashboard,
            tileID: tileID
        )

        VStack(alignment: .leading, spacing: 12) {
            settingsSection("General") {
                Toggle("Enabled", isOn: Binding(
                    get: { currentModel.isEnabled },
                    set: { v in var u = currentModel; u.isEnabled = v; updateModel(u) }
                ))
                VStack(alignment: .leading, spacing: 2) {
                    Toggle("Listen outside Live mode", isOn: Binding(
                        get: { currentModel.listensOutsideLiveMode },
                        set: { v in var u = currentModel; u.listensOutsideLiveMode = v; updateModel(u) }
                    ))
                    Text(currentModel.listensOutsideLiveMode
                         ? "Keeps transcribing while you edit, so word triggers still fire. Inputs set to “Only in Live mode” still stop."
                         : "Transcribes only in Live mode.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                ModuleSettingsTextFieldRow("Label", text: Binding(
                    get: { currentModel.label },
                    set: { v in var u = currentModel; u.label = v; updateModel(u) }
                ), prompt: "Live Transcription")
            }

            liveTranscription_sourcesSection(ctx: ctx)

            settingsSection("Display") {
                Toggle("Relative timestamps", isOn: LiveTranscriptionRetentionBindings.relativeTimestamps(
                    get: { currentModel.usesRelativeTimestamps },
                    set: { v in var u = currentModel; u.usesRelativeTimestamps = v; updateModel(u) }
                ))
            }

            liveTranscription_historySection(currentModel: currentModel, updateModel: updateModel)

            ModuleSettingsAdvancedSection(
                footnote: "Copy, export and clear the transcript from the tile's ••• menu."
            ) {
                Toggle("Show diagnostics", isOn: Binding(
                    get: { currentModel.showsDiagnostics },
                    set: { v in var u = currentModel; u.showsDiagnostics = v; updateModel(u) }
                ))
            }
        }
    }

    // MARK: - Shared helpers

    /// A small tappable link that opens the Audio Inputs configuration sheet.
    /// The Input row SPL, RTA and Spectrograph share: the audio inputs set up in Settings ›
    /// Audio, with None. None stays a real choice (a meter with no input), so a new tile isn't
    /// pointed at an input on its own.
    func audioInputPicker(selection: Binding<UUID?>) -> some View {
        ModuleSourcePicker(
            "Input",
            options: AudioInputsConfigStore.shared.inputs.map {
                ModuleSourceOption(id: $0.id, name: $0.name, color: $0.color.swiftUIColor)
            },
            selection: selection,
            emptyMessage: "No audio inputs are set up yet.",
            page: .audioInputs
        )
    }

    // MARK: - Console Meters Module Settings

    @ViewBuilder func moduleSettings_consoleMeters(module: DashboardModuleModel) -> some View {
        let moduleID = module.id
        let currentModel: ConsoleMetersModuleModel = {
            if let latest = editableModules.first(where: { $0.id == moduleID }),
               case .consoleMeters(let m) = latest.kind { return m }
            if case .consoleMeters(let m) = module.kind { return m }
            return ConsoleMetersModuleModel()
        }()
        let consoles = ExternalDevicesStore.shared.devices.filter(ConsoleMetersModuleModel.isSupportedConsole)
        let selectedConsole: ExternalDeviceConfig? = currentModel
            .resolvedDeviceID(in: ExternalDevicesStore.shared.devices)
            .flatMap { id in consoles.first { $0.id == id } }
        let maxChannel = selectedConsole.map(ConsoleMetersModuleModel.maxChannel(for:)) ?? ConsoleMetersModuleModel.maxChannel
        let update: (ConsoleMetersModuleModel) -> Void = { updated in
            var clamped = updated
            let console = updated.resolvedDeviceID(in: ExternalDevicesStore.shared.devices)
                .flatMap { id in consoles.first { $0.id == id } }
            clamped.clamp(maxChannel: console.map(ConsoleMetersModuleModel.maxChannel(for:)) ?? ConsoleMetersModuleModel.maxChannel)
            commitModuleEdit(moduleID, settingsName: "Console Meters") { $0.kind = .consoleMeters(clamped) }
            persistChanges()
        }

        VStack(alignment: .leading, spacing: 12) {
            settingsSection("Console") {
                ModuleSourcePicker(
                    "Console",
                    options: consoles.map { ModuleSourceOption(id: $0.id, name: $0.name) },
                    selection: Binding<UUID?>(
                        get: { currentModel.resolvedDeviceID(in: ExternalDevicesStore.shared.devices) },
                        set: { v in var u = currentModel; u.deviceID = v; update(u) }
                    ),
                    emptyMessage: "Add an X32, M32, WING or DiGiCo console, or a KLANG processor.",
                    page: .externalDevices
                ) {
                    if let selectedConsole {
                        ConsoleMeterStatusLine(
                            device: selectedConsole,
                            display: ConsoleMeterHub.shared.display(for: selectedConsole.id)
                        )
                        if case .digico(_, let port, let replyPort)? = ConsoleMetersModuleModel.meterEndpoint(for: selectedConsole) {
                            ModuleSettingsFootnote("Uses this Mac's DiGiCo Pad entry: console port \(String(port)), reply port \(String(replyPort)).")
                        } else if ConsoleMetersModuleModel.isKLANG(selectedConsole) {
                            ModuleSettingsFootnote("One meter per in-ear mix: the louder side of its output.")
                        }
                    }
                }
            }
            settingsSection(selectedConsole?.kind == .klangProcessor ? "Mixes" : "Channels") {
                ConsoleMeterChannelsEditor(
                    model: currentModel,
                    maxChannel: maxChannel,
                    listedCount: selectedConsole.map(ConsoleMetersModuleModel.listedChannelCount(for:)) ?? X32MeterProtocol.inputChannelCount,
                    names: selectedConsole.map(ConsoleMetersModuleModel.channelNames(for:)) ?? [:],
                    onChange: update
                )
            }
            settingsSection("Display") {
                Picker("Style", selection: Binding(
                    get: { currentModel.style },
                    set: { v in var u = currentModel; u.style = v; update(u) }
                )) {
                    ForEach(ConsoleMetersModuleModel.Style.allCases, id: \.self) { style in
                        Text(style.title).tag(style)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                Toggle("Channel names", isOn: Binding(
                    get: { currentModel.showChannelNames },
                    set: { v in var u = currentModel; u.showChannelNames = v; update(u) }
                ))
                if currentModel.style != .bridge {
                    Toggle("dB numbers on rows", isOn: Binding(
                        get: { currentModel.showDBValues },
                        set: { v in var u = currentModel; u.showDBValues = v; update(u) }
                    ))
                }
                Toggle("Peak hold", isOn: Binding(
                    get: { currentModel.showPeakHold },
                    set: { v in var u = currentModel; u.showPeakHold = v; update(u) }
                ))
                if let selectedConsole, ConsoleMetersModuleModel.readsDynamics(from: selectedConsole) {
                    Toggle("Compressor and gate", isOn: Binding(
                        get: { currentModel.showDynamics },
                        set: { v in var u = currentModel; u.showDynamics = v; update(u) }
                    ))
                    Text("Orange shows gain reduction, up to 18 dB. The gate light is green when open, yellow while closing and red when shut. Each one shows only while it's switched in.")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }
    // MARK: - Music Player Module Settings

    @ViewBuilder func moduleSettings_musicPlayer(module: DashboardModuleModel) -> some View {
        let moduleID = module.id
        let currentModel: MusicPlayerModuleModel = {
            if let latest = editableModules.first(where: { $0.id == moduleID }),
               case .musicPlayer(let m) = latest.kind { return m }
            if case .musicPlayer(let m) = module.kind { return m }
            return MusicPlayerModuleModel()
        }()
        let update: (MusicPlayerModuleModel) -> Void = { updated in
            var clamped = updated
            clamped.clamp()
            commitModuleEdit(moduleID, settingsName: "Music Player") { $0.kind = .musicPlayer(clamped) }
            persistChanges()
        }

        VStack(alignment: .leading, spacing: 12) {
            settingsSection("Player") {
                ModuleSettingsRow("Player") {
                    Picker("Player", selection: Binding(
                        get: { currentModel.app },
                        set: { v in var u = currentModel; u.app = v; update(u) }
                    )) {
                        Section("On this Mac") {
                            ForEach(MusicPlayerApp.onThisMac) { app in
                                Text(app.pickerTitle).tag(app)
                            }
                        }
                        Section("Through a signed-in account") {
                            ForEach(MusicPlayerApp.throughAccount) { app in
                                Text(app.pickerTitle).tag(app)
                            }
                        }
                    }
                    .labelsHidden()
                }
                MusicPlayerSetupStatusView(app: currentModel.app)
                    .id(currentModel.app)
                ModuleSettingsFootnote(MusicPlayerApp.settingsFootnote(currentModel.app))
                ModuleSourceSettingsLink(page: .music)
            }
            settingsSection("Show") {
                Toggle("Album art", isOn: Binding(
                    get: { currentModel.showsArtwork },
                    set: { v in var u = currentModel; u.showsArtwork = v; update(u) }
                ))
                Toggle("Volume slider", isOn: Binding(
                    get: { currentModel.showsVolume },
                    set: { v in var u = currentModel; u.showsVolume = v; update(u) }
                ))
                Toggle("Fade Out button", isOn: Binding(
                    get: { currentModel.showsFadeOutButton },
                    set: { v in var u = currentModel; u.showsFadeOutButton = v; update(u) }
                ))
                if currentModel.app.supportsPlaylists {
                    Toggle("Playlists menu", isOn: Binding(
                        get: { currentModel.showsPlaylists },
                        set: { v in var u = currentModel; u.showsPlaylists = v; update(u) }
                    ))
                }
                if currentModel.showsFadeOutButton {
                    ModuleSettingsRow("Fade length") {
                        Text(MusicFade.secondsText(currentModel.fadeOutSeconds))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                        Stepper("Fade length", value: Binding(
                            get: { currentModel.fadeOutSeconds },
                            set: { v in var u = currentModel; u.fadeOutSeconds = v; update(u) }
                        ), in: 1...MusicActionConfig.maxSeconds, step: 1)
                            .labelsHidden()
                    }
                    ModuleSettingsFootnote("Fades to silence, pauses, then puts the volume back so the next Play isn\u{2019}t silent.")
                }
            }
            settingsSection("Controls") {
                Toggle("Allow while editing", isOn: Binding(
                    get: { currentModel.worksWhileEditing },
                    set: { v in var u = currentModel; u.worksWhileEditing = v; update(u) }
                ))
            }
        }
    }

    // MARK: - Planning Center LIVE Module Settings

    @ViewBuilder func moduleSettings_pcoLive(module: DashboardModuleModel) -> some View {
        let moduleID = module.id
        let currentModel: PCOLiveModuleModel = {
            if let latest = editableModules.first(where: { $0.id == moduleID }),
               case .pcoLive(let m) = latest.kind { return m }
            if case .pcoLive(let m) = module.kind { return m }
            return PCOLiveModuleModel()
        }()
        let update: (PCOLiveModuleModel) -> Void = { updated in
            var clamped = updated
            clamped.clamp()
            commitModuleEdit(moduleID, settingsName: "Planning Center LIVE") { $0.kind = .pcoLive(clamped) }
            persistChanges()
        }
        let planText: String = {
            let plan = [tab.serviceTypeName, tab.planTitle ?? tab.planDateLabel]
                .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            return plan.isEmpty ? "No plan chosen. Choose one in Tab Settings." : plan.joined(separator: " \u{00B7} ")
        }()

        VStack(alignment: .leading, spacing: 12) {
            settingsSection("Plan") {
                Text(planText)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                ModuleSettingsFootnote("Follows the tab\u{2019}s plan in Planning Center LIVE using your Planning Center sign-in.")
            }
            settingsSection("Control") {
                Toggle("Next and Back buttons", isOn: Binding(
                    get: { currentModel.showsControls },
                    set: { v in var u = currentModel; u.showsControls = v; update(u) }
                ))
                ModuleSettingsFootnote("Runs LIVE from this tile, for everyone watching it. The buttons work in Live Mode, once you take control. Automations set to \u{201C}LIVE item changed\u{201D} fire when Planning Center confirms the move.")
            }
            settingsSection("Countdown") {
                ModuleSettingsRow("Count down to") {
                    Picker("Count down to", selection: Binding(
                        get: { currentModel.countdownMode },
                        set: { v in var u = currentModel; u.countdownMode = v; update(u) }
                    )) {
                        ForEach(PCOLiveCountdownMode.allCases) { mode in
                            Text(mode.title).tag(mode)
                        }
                    }
                    .labelsHidden()
                    .fixedSize()
                }
                ModuleSettingsRow("Warn") {
                    Picker("Warn", selection: Binding(
                        get: { currentModel.warningSeconds },
                        set: { v in var u = currentModel; u.warningSeconds = v; update(u) }
                    )) {
                        ForEach(PCOLiveModuleModel.warningChoices, id: \.self) { seconds in
                            Text(seconds == 0 ? "Off" : "\(PCOLiveClock.format(seconds: seconds)) before the end").tag(seconds)
                        }
                    }
                    .labelsHidden()
                    .fixedSize()
                }
                ModuleSettingsFootnote(Self.pcoLiveCountdownFootnote(currentModel.countdownMode))
            }
            settingsSection("Show") {
                Toggle("Next item", isOn: Binding(
                    get: { currentModel.showsNext },
                    set: { v in var u = currentModel; u.showsNext = v; update(u) }
                ))
                Toggle("Service clock", isOn: Binding(
                    get: { currentModel.showsServiceClock },
                    set: { v in var u = currentModel; u.showsServiceClock = v; update(u) }
                ))
                Toggle("Who\u{2019}s running LIVE", isOn: Binding(
                    get: { currentModel.showsController },
                    set: { v in var u = currentModel; u.showsController = v; update(u) }
                ))
                Toggle("Item description", isOn: Binding(
                    get: { currentModel.showsItemDetail },
                    set: { v in var u = currentModel; u.showsItemDetail = v; update(u) }
                ))
                ModuleSettingsFootnote("Short tiles leave out the description, then the service clock, then the next item.")
            }
            settingsSection("Updates") {
                ModuleSettingsRow("Check LIVE every") {
                    Picker("Check LIVE every", selection: Binding(
                        get: { currentModel.updateIntervalSeconds },
                        set: { v in var u = currentModel; u.updateIntervalSeconds = v; update(u) }
                    )) {
                        ForEach(PCOLiveModuleModel.updateIntervalChoices, id: \.self) { seconds in
                            Text("\(seconds) s").tag(seconds)
                        }
                    }
                    .labelsHidden()
                    .fixedSize()
                }
                ModuleSettingsFootnote("A new item shows within this time; the countdown itself ticks every second. Every tile and trigger on this computer shares one check per plan, and Relay slows down if Planning Center asks it to.")
            }
        }
    }

    static func pcoLiveCountdownFootnote(_ mode: PCOLiveCountdownMode) -> String {
        switch mode {
        case .fullItemLength:
            return "The item\u{2019}s whole planned length from when it started, even if the service is running long."
        case .endItemOnTime:
            return "Until the item\u{2019}s planned end time in this service, so it stays in step with the plan."
        case .endServiceOnTime:
            return "What\u{2019}s left for this item if the service is to end on time, given the items still to come."
        }
    }

    // MARK: - KLANG Cue Module Settings

    @ViewBuilder func moduleSettings_klangCue(module: DashboardModuleModel) -> some View {
        let moduleID = module.id
        let currentModel: KLANGCueModuleModel = {
            if let latest = editableModules.first(where: { $0.id == moduleID }),
               case .klangCue(let m) = latest.kind { return m }
            if case .klangCue(let m) = module.kind { return m }
            return KLANGCueModuleModel()
        }()
        let processors = ExternalDevicesStore.shared.devices.filter { KLANGCueModuleModel.isKLANG($0) }
        let selected: ExternalDeviceConfig? = currentModel
            .resolvedDeviceID(in: ExternalDevicesStore.shared.devices)
            .flatMap { id in processors.first { $0.id == id } }
        let state = selected.flatMap { KLANGProcessorHub.shared.snapshot(for: $0.id)?.state }
        let mixCount = (state?.mixCount ?? 0) > 0 ? state!.mixCount : ConsoleMetersModuleModel.klangMaxMix
        let update: (KLANGCueModuleModel) -> Void = { updated in
            var clamped = updated
            clamped.clamp()
            commitModuleEdit(moduleID, settingsName: "KLANG Cue") { $0.kind = .klangCue(clamped) }
            persistChanges()
        }
        let cueProblem: String? = selected.flatMap { device in
            KLANGProcessorHub.settingsProblem(.cue(mix: 0), device: device, control: KLANGControlStore.shared.settings(for: device.id))?
                .errorDescription
        }

        VStack(alignment: .leading, spacing: 12) {
            settingsSection("Processor") {
                ModuleSourcePicker(
                    "Processor",
                    options: processors.map { ModuleSourceOption(id: $0.id, name: $0.name) },
                    selection: Binding<UUID?>(
                        get: { currentModel.resolvedDeviceID(in: ExternalDevicesStore.shared.devices) },
                        set: { v in var u = currentModel; u.deviceID = v; update(u) }
                    ),
                    emptyMessage: "Add a KLANG processor.",
                    page: .externalDevices
                ) {
                    if let cueProblem {
                        Label(cueProblem, systemImage: "exclamationmark.triangle.fill")
                            .font(.caption)
                            .foregroundStyle(.yellow)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    ModuleSettingsFootnote("Plays a mix on the processor\u{2019}s cue output, as KLANG:app\u{2019}s Engineer Cue does. The processor doesn\u{2019}t report its cue, so a cue set in KLANG:app doesn\u{2019}t light here.")
                }
            }
            settingsSection("Mixes") {
                Toggle("Every mix", isOn: Binding(
                    get: { currentModel.mixes == nil },
                    set: { v in var u = currentModel; u.mixes = v ? nil : Array(1...mixCount); update(u) }
                ))
                if let picked = currentModel.mixes {
                    ForEach(1...mixCount, id: \.self) { mix in
                        let name = state?.mixes[mix]?.name ?? ""
                        Toggle(name.isEmpty ? "Mix \(mix)" : "\(mix) \u{00B7} \(name)", isOn: Binding(
                            get: { picked.contains(mix) },
                            set: { on in
                                var u = currentModel
                                var list = Set(u.mixes ?? [])
                                if on { list.insert(mix) } else { list.remove(mix) }
                                u.mixes = Array(list).sorted()
                                update(u)
                            }
                        ))
                    }
                }
            }
            settingsSection("Layout") {
                ModuleSettingsRow("Columns") {
                    Text(currentModel.columns == 0 ? "Fit to width" : "\(currentModel.columns)")
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                    Stepper("Columns", value: Binding(
                        get: { currentModel.columns },
                        set: { v in var u = currentModel; u.columns = v; update(u) }
                    ), in: 0...KLANGCueModuleModel.maxColumns)
                        .labelsHidden()
                }
                Toggle("Cue Off button", isOn: Binding(
                    get: { currentModel.showsOffButton },
                    set: { v in var u = currentModel; u.showsOffButton = v; update(u) }
                ))
                Toggle("Press the cued mix again to turn cue off", isOn: Binding(
                    get: { currentModel.tapCuedMixToTurnOff },
                    set: { v in var u = currentModel; u.tapCuedMixToTurnOff = v; update(u) }
                ))
                Toggle("Allow while editing", isOn: Binding(
                    get: { currentModel.worksWhileEditing },
                    set: { v in var u = currentModel; u.worksWhileEditing = v; update(u) }
                ))
            }
        }
    }
}
