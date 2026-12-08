import Foundation

/// The tiles on every tab of a dashboard whose work other tabs depend on: Live Transcription
/// (word triggers, transcript), dB Reader (dB threshold triggers) and ProPresenter
/// (ProPresenter triggers, shared values). Hidden tiles are left out, as they are on screen,
/// and so are tabs synced from another computer: that computer runs them.
struct OffTabTileInventory: Equatable {
    struct Transcription: Equatable {
        var tabId: UUID
        var model: LiveTranscriptionModuleModel
    }

    struct DbReader: Equatable {
        var tileId: UUID
        var model: DbReaderModuleModel
    }

    /// Keyed by tile id, as transcription controllers are.
    var transcription: [UUID: Transcription] = [:]
    /// Keyed by module id, as dB Reader controllers are.
    var dbReaders: [UUID: DbReader] = [:]
    /// Keyed by module id; each config's `id` is its module id, as the tile view sets it.
    var proPresenter: [UUID: ProPresenterModuleConfig] = [:]

    init() {}

    init(tabs: [DashboardTab]) {
        for tab in tabs where tab.syncGroupID == nil || tab.syncIsOwner {
            for tile in tab.tiles where !tile.isHidden {
                for module in tile.modules ?? [] {
                    switch module.kind {
                    case .liveTranscription(let model):
                        transcription[tile.id] = Transcription(tabId: tab.id, model: model)
                    case .dbReader(let model):
                        dbReaders[module.id] = DbReader(tileId: tile.id, model: model)
                    case .proPresenter:
                        var config = module.proPresenterConfig ?? ProPresenterModuleConfig()
                        config.id = module.id
                        proPresenter[module.id] = config
                    default:
                        break
                    }
                }
            }
        }
    }
}

/// Keeps a dashboard's Live Transcription, dB Reader and ProPresenter tiles running while
/// their tab isn't showing (only the showing tab's tiles are drawn, and a tile's view is what
/// used to start and stop its work). Their controllers are shared with the tile views, which
/// drive them the same way while they are on screen.
@MainActor
final class OffTabTileKeeper {
    private var running = OffTabTileInventory()
    private var lastIsLive: Bool?
    private let proPresenterOwnerId = UUID()

    /// Call when the tabs, Live mode or (on iPad) the app's foreground state change.
    func update(tabs: [DashboardTab], isLiveMode: Bool, isSceneActive: Bool = true) {
        let current = OffTabTileInventory(tabs: tabs)
        let isLive = isLiveMode && isSceneActive
        let liveChanged = lastIsLive != isLive

        updateTranscription(current, tabs: tabs, isLiveMode: isLiveMode, isSceneActive: isSceneActive)
        updateDbReaders(current, isLive: isLive, liveChanged: liveChanged)
        updateProPresenter(current, isLive: isLive, liveChanged: liveChanged)

        running = current
        lastIsLive = isLive
    }

    /// Stops everything this dashboard was running: it is closing.
    func shutDown() {
        for tileId in running.transcription.keys {
            LiveTranscriptionController.evict(tileId: tileId)
        }
        DbReaderControllerStore.shared.evict(moduleIds: Set(running.dbReaders.keys))
        for moduleId in running.proPresenter.keys {
            ProPresenterModulePlugin.sharedService.stopPolling(moduleID: moduleId)
        }
        running = OffTabTileInventory()
        lastIsLive = nil
    }

    // MARK: - Kinds

    private func updateTranscription(_ current: OffTabTileInventory, tabs: [DashboardTab], isLiveMode: Bool, isSceneActive: Bool) {
        let locale = Self.transcriptionLocaleIdentifier()
        for (tileId, item) in current.transcription {
            guard let tab = tabs.first(where: { $0.id == item.tabId }) else { continue }
            let controller = LiveTranscriptionController.shared(
                tabId: tab.id,
                tileId: tileId,
                settings: item.model,
                tabSnapshot: tab,
                transcriptionLocaleIdentifier: locale
            )
            if running.transcription[tileId]?.model != item.model {
                controller.updateSettings(item.model)
            }
            controller.updateTabSnapshot(tab)
            controller.updateTranscriptionPreferences(localeIdentifier: locale)
            controller.setSceneActive(isSceneActive)
            controller.setLiveMode(isLiveMode)
            controller.setLinkState(true)
        }
        for tileId in Set(running.transcription.keys).subtracting(current.transcription.keys) {
            LiveTranscriptionController.evict(tileId: tileId)
        }
    }

    /// In Live mode a meter runs whether or not its tile is drawn. Deleted meters are evicted
    /// by the dashboard's own tabs-change pass.
    private func updateDbReaders(_ current: OffTabTileInventory, isLive: Bool, liveChanged: Bool) {
        guard isLive || liveChanged else { return }
        for (moduleId, item) in current.dbReaders {
            let controller = DbReaderControllerStore.shared.controller(
                moduleId: moduleId,
                tileId: item.tileId,
                settings: item.model
            )
            if isLive {
                controller.setTileActive(true)
                controller.setLiveMode(true)
            } else {
                controller.setLiveMode(false)
            }
        }
    }

    /// In Live mode each ProPresenter module polls whether or not its tile is drawn; a tile
    /// on screen may own the polling, which is left as it is.
    private func updateProPresenter(_ current: OffTabTileInventory, isLive: Bool, liveChanged: Bool) {
        let service = ProPresenterModulePlugin.sharedService
        for (moduleId, config) in current.proPresenter {
            service.setConfig(moduleID: moduleId, config: config)
            if isLive {
                let restartForChange = running.proPresenter[moduleId].map { Self.pollingSettingsDiffer($0, config) } ?? false
                if service.stateByModuleID[moduleId]?.isPolling != true || restartForChange {
                    service.startPolling(moduleID: moduleId, config: config, ownerID: proPresenterOwnerId)
                }
            } else if liveChanged {
                service.stopPolling(moduleID: moduleId)
            }
        }
        for moduleId in Set(running.proPresenter.keys).subtracting(current.proPresenter.keys) {
            service.stopPolling(moduleID: moduleId)
        }
    }

    /// The settings the tile view restarts polling for.
    private static func pollingSettingsDiffer(_ old: ProPresenterModuleConfig, _ new: ProPresenterModuleConfig) -> Bool {
        old.connectionProfileID != new.connectionProfileID
            || old.dataMode != new.dataMode
            || old.pollIntervalOverride != new.pollIntervalOverride
    }

    /// The transcription language the tile views use: the transcription setting, else the
    /// app language, else the system's.
    static func transcriptionLocaleIdentifier(defaults: UserDefaults = .standard) -> String? {
        let transcription = (defaults.string(forKey: "dashboard_transcription_locale_identifier") ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if !transcription.isEmpty { return transcription }
        let app = (defaults.string(forKey: "dashboard_app_language_locale_identifier") ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return app.isEmpty ? nil : app
    }
}
