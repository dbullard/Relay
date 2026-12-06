//
//  TutorialStoryboards.swift
//  Relay
//
//  The scripted scenes behind each Learn Relay clip, and the sample dashboard they play on.
//  Everything shown is labelled as sample content (ui-rules W1). DEBUG builds on macOS only.
//

#if os(macOS) && DEBUG
import SwiftUI

/// Sample dashboard content. Fixed ids so storyboards can aim at tiles.
enum TutorialDemoContent {
    static let runOfShowTileID = UUID(uuidString: "7D9B2C10-0000-4000-8000-000000000001")!
    static let clockTileID = UUID(uuidString: "7D9B2C10-0000-4000-8000-000000000002")!
    static let notesTileID = UUID(uuidString: "7D9B2C10-0000-4000-8000-000000000003")!

    static func text(_ header: String, _ body: String) -> DashboardModuleModel {
        DashboardModuleModel(
            kind: .text(TextModuleModel(header: header, content: AttributedString(body))),
            order: 0
        )
    }

    static func tile(
        id: UUID = UUID(),
        name: String = "",
        modules: [DashboardModuleModel],
        origin: CGPoint,
        size: CGSize
    ) -> DashboardTileModel {
        var tile = DashboardTileModel(
            id: id,
            kind: .empty,
            modules: modules,
            offset: CGSize(width: origin.x, height: origin.y),
            size: size
        )
        tile.name = name
        return tile
    }

    /// A small "sample service" tab: run of show, a clock and stage notes.
    static func sampleServiceTab(includeNotes: Bool = true) -> DashboardTab {
        var tiles = [
            tile(
                id: runOfShowTileID,
                name: "Run of Show",
                modules: [text("Run of Show (sample)", "9:50  Walk-in music\n10:00  Welcome\n10:05  Opening song\n10:20  Message")],
                origin: CGPoint(x: 80, y: 120),
                size: CGSize(width: 420, height: 300)
            ),
            tile(
                id: clockTileID,
                name: "Clock",
                modules: [DashboardModuleModel.newModule(kind: .time, order: 0)],
                origin: CGPoint(x: 560, y: 120),
                size: CGSize(width: 360, height: 140)
            )
        ]
        if includeNotes {
            tiles.append(tile(
                id: notesTileID,
                name: "Stage Notes",
                modules: [text("Stage Notes (sample)", "Drum riser moves stage left after the opening song.")],
                origin: CGPoint(x: 560, y: 300),
                size: CGSize(width: 360, height: 120)
            ))
        }
        return DashboardTab(name: "Sample Service", tiles: tiles)
    }

    /// One large Shure Overview tile; its receivers come from the wireless simulator.
    static func wirelessTab() -> DashboardTab {
        var tab = DashboardTab(name: "Wireless (sample)", tiles: [
            tile(
                name: "Wireless",
                modules: [DashboardModuleModel.newModule(kind: .shureOverview, order: 0)],
                origin: CGPoint(x: 60, y: 60),
                size: CGSize(width: 1160, height: 680)
            )
        ])
        // The window's size, so Live mode shows the tile at 100%.
        tab.canvasSize = CGSize(width: 1280, height: 800)
        return tab
    }
}

enum TutorialStoryboards {
    static var all: [TutorialStoryboard] {
        [tilesAndModules, arrangeTiles, inspector, tabsOverview, liveMode, lanSharing,
         automationBasics, wiring, universal, externalDevices, wireless, variables, settings]
    }

    /// Experiments, run only when named: `capture-tutorial-media.sh probe-<name> --keep`.
    static var probes: [TutorialStoryboard] {
        [probeSettingsSearch, probeAutomation, probeScope, probeVariables, probeLearn, probeLearnAutomation, probeShowMe]
    }

    /// The Learn Relay window itself, opened from Help on the canvas (for screenshots).
    static let probeLearn = TutorialStoryboard(
        id: "probe-learn",
        prepare: canvasScene(),
        perform: { session in
            await session.wait(0.4)
            session.post(.prodlinkStartTutorial)
            await session.wait(2.5)
            session.logViews(matching: "Button")
        },
        cleanUp: { session in
            session.pressEscape()
            await session.wait(0.8)
        }
    )

    /// Show Me on the first lesson: Learn Relay closes and the + button is spotlit.
    static let probeShowMe = TutorialStoryboard(
        id: "probe-showme",
        prepare: { session in
            await canvasScene()(session)
            await session.wait(0.4)
            session.post(.prodlinkStartTutorial)
            await session.wait(1.5)
        },
        perform: { session in
            await session.tap(.point(CGPoint(x: 475, y: 691)))
            await session.wait(2.0)
            session.hidePointer()
        },
        cleanUp: { session in
            session.pressEscape()
            await session.wait(0.8)
        }
    )

    /// Learn Relay opened from Automation: it starts on the Automation lesson.
    static let probeLearnAutomation = TutorialStoryboard(
        id: "probe-learn-automation",
        prepare: { session in
            session.post(.dashboardCanvasViewRequested)
            session.command(.loadDemo([TutorialDemoContent.sampleServiceTab()]))
            await session.wait(0.6)
            session.post(.dashboardAutomationViewRequested)
            await session.wait(1.0)
        },
        perform: { session in
            await session.wait(0.4)
            session.post(.prodlinkStartTutorial)
            await session.wait(2.5)
        },
        cleanUp: { session in
            session.pressEscape()
            await session.wait(0.8)
        }
    )

    static let probeVariables = TutorialStoryboard(
        id: "probe-variables",
        prepare: { session in
            session.post(.dashboardCanvasViewRequested)
            session.command(.loadDemo([TutorialDemoContent.wirelessTab()]))
            await session.wait(3.0)
            session.post(.relayShowSharedValues)
            await session.wait(1.2)
            await session.useWindow(identifierContaining: "shared-values")
        },
        perform: { session in
            await session.wait(1.0)
            session.logAnchors()
            session.logViews(matching: "field")
            session.logViews(matching: "button")
        },
        cleanUp: { session in
            session.key("w", keyCode: 13, modifiers: .command)
            session.useMainWindow()
            await session.wait(0.5)
        }
    )

    static let probeScope = TutorialStoryboard(
        id: "probe-scope",
        prepare: canvasScene(),
        perform: { session in
            session.post(.dashboardAutomationViewRequested)
            await session.wait(1.5)
            await session.tap(.anchor("root.tabs"))
            await session.wait(1.2)
            session.logViews(matching: "window")
            session.logAnchors()
        },
        cleanUp: closeSheet
    )

    static let probeAutomation = TutorialStoryboard(
        id: "probe-automation",
        prepare: canvasScene(),
        perform: { session in
            session.post(.dashboardAutomationViewRequested)
            await session.wait(1.5)
            session.logAnchors()
            session.post(Notification.Name("Relay.GraphAddNodeRequested"))
            await session.wait(1.2)
            session.logViews(matching: "field")
            session.logAnchors()
        },
        cleanUp: closeSheet
    )

    static let probeSettingsSearch = TutorialStoryboard(
        id: "probe-settings",
        prepare: canvasScene(),
        perform: { session in
            session.post(.openSettingsRequested)
            await session.wait(1.5)
            session.logViews(matching: "search")
            session.logViews(matching: "textfield")
            session.logViews(matching: "field")
        },
        cleanUp: closeSheet
    )

    private static let sample = TutorialDemoContent.self

    /// Puts the sample dashboard on the canvas.
    private static func canvasScene(
        _ tabs: [DashboardTab] = [TutorialDemoContent.sampleServiceTab()],
        pan: CGSize = .zero
    ) -> @MainActor (TutorialCaptureSession) async -> Void {
        { session in
            session.post(.dashboardCanvasViewRequested)
            session.command(.loadDemo(tabs, pan: pan))
        }
    }

    /// Closes Settings or any other sheet the storyboard opened.
    private static let closeSheet: @MainActor (TutorialCaptureSession) async -> Void = { session in
        session.pressEscape()
        await session.wait(0.4)
        session.pressEscape()
        await session.wait(0.6)
    }

    // MARK: Build a dashboard

    /// + › Add Tile, pick Text in the module catalog, then drag the new tile into place and
    /// make it wider.
    static let tilesAndModules = TutorialStoryboard(
        id: "tiles-and-modules",
        prepare: canvasScene([TutorialDemoContent.sampleServiceTab(includeNotes: false)]),
        perform: { session in
            let before = session.tileIDs()
            await session.wait(0.4)
            await session.tap(.anchor("root.addButton"))
            await session.wait(0.4)
            await session.tap(.anchor("addMenu.addTile"))
            await session.wait(1.0)
            await session.tap(.view(NSTextField.self))
            await session.type("text")
            await session.wait(0.5)
            await session.tap(.sheetAnchor("catalog.text"))
            await session.wait(0.6)
            session.pressReturn()
            await session.wait(1.0)
            guard let newTile = session.tileIDs().subtracting(before).first,
                  let frame = session.tileFrame(newTile),
                  let runOfShow = session.tileFrame(sample.runOfShowTileID) else { return }
            // Under the run of show, left edges lined up.
            await session.drag(
                from: .tile(newTile, unit: CGPoint(x: 0.5, y: 0.35)),
                by: CGSize(width: runOfShow.minX - frame.minX, height: runOfShow.maxY + 40 - frame.minY)
            )
            await session.wait(0.3)
            guard let moved = session.tileFrame(newTile) else { return }
            // Bottom-right corner, just inside the tile, out to the run of show's width.
            await session.drag(
                from: .point(CGPoint(x: moved.maxX - 3, y: moved.maxY - 3)),
                by: CGSize(width: runOfShow.width - moved.width, height: 0),
                duration: 0.8
            )
            await session.wait(1.0)
        }
    )

    /// Marquee-select three tiles, then Distribute Horizontally in the layout bar.
    static let arrangeTiles = TutorialStoryboard(
        id: "arrange-tiles",
        // Distribute fills the canvas. A small canvas, moved down below the toolbar, keeps the
        // full-height columns in view.
        prepare: canvasScene([{
            var tab = TutorialDemoContent.sampleServiceTab()
            tab.canvasSize = CGSize(width: 1080, height: 600)
            return tab
        }()], pan: CGSize(width: 100, height: 115)),
        perform: { session in
            await session.wait(0.4)
            // A marquee from empty canvas selects all three (works on Mac and iPad alike).
            guard let runOfShow = session.tileFrame(sample.runOfShowTileID),
                  let notes = session.tileFrame(sample.notesTileID) else { return }
            await session.drag(
                from: .point(CGPoint(x: runOfShow.minX - 30, y: runOfShow.minY - 22)),
                to: .point(CGPoint(x: notes.maxX + 30, y: notes.maxY + 30)),
                duration: 1.0
            )
            await session.wait(0.7)
            await session.tap(.anchor("layoutBar.distributeHorizontally"))
            await session.movePointer(to: .point(CGPoint(x: 1180, y: 690)), duration: 0.6)
            await session.wait(1.4)
        }
    )

    /// Double-click a tile to open the Inspector, then switch to Formatting.
    static let inspector = TutorialStoryboard(
        id: "inspector",
        prepare: canvasScene(),
        perform: { session in
            await session.wait(0.4)
            await session.tap(.tile(sample.notesTileID, unit: CGPoint(x: 0.5, y: 0.75)), count: 2)
            await session.wait(1.4)
            await session.tap(.anchorUnit("inspector.sections", CGPoint(x: 0.75, y: 0.5)))
            await session.wait(1.6)
        },
        cleanUp: { session in
            session.post(.dashboardToggleInspectorRequested)
            await session.wait(0.5)
        }
    )

    /// ⌘K: type a tab's name to switch to it, then a tile's name to jump back to that tile.
    static let tabsOverview = TutorialStoryboard(
        id: "tabs-overview",
        prepare: canvasScene([
            TutorialDemoContent.sampleServiceTab(),
            DashboardTab(name: "Stage Display (sample)", tiles: [
                TutorialDemoContent.tile(
                    modules: [TutorialDemoContent.text("Stage Display (sample)", "Countdown and lyrics for the band go here.")],
                    origin: CGPoint(x: 80, y: 120),
                    size: CGSize(width: 520, height: 200)
                )
            ])
        ]),
        perform: { session in
            await session.wait(0.4)
            await session.movePointer(to: .point(CGPoint(x: 700, y: 520)))
            session.key("k", keyCode: 40, modifiers: .command)
            await session.wait(0.7)
            await session.type("stage display")
            await session.wait(0.8)
            session.pressReturn()
            await session.wait(1.4)
            session.key("k", keyCode: 40, modifiers: .command)
            await session.wait(0.7)
            await session.type("run of show")
            await session.wait(0.8)
            session.pressReturn()
            await session.wait(1.6)
        }
    )

    // MARK: Run the show

    /// Live hides the editing chrome; the poster is the live dashboard.
    static let liveMode = TutorialStoryboard(
        id: "live-mode",
        // Live fits the canvas to the window; a canvas just around the tiles fills the frame.
        prepare: canvasScene([{
            var tab = TutorialDemoContent.sampleServiceTab()
            tab.canvasSize = CGSize(width: 1000, height: 500)
            return tab
        }()]),
        perform: { session in
            await session.wait(0.5)
            await session.tap(.anchor("root.liveMode"))
            await session.wait(0.6)
            await session.movePointer(to: .point(CGPoint(x: 1100, y: 700)), duration: 0.8)
            await session.wait(2.0)
        },
        cleanUp: { session in
            session.post(Notification.Name("Relay.ToggleLiveModeRequested"))
            await session.wait(1.0)
        }
    )

    static let lanSharing = TutorialStoryboard(
        id: "lan-sharing",
        prepare: canvasScene(),
        perform: { session in
            await session.wait(0.4)
            session.post(.openSettingsRequested, userInfo: [
                DashboardSettingsInitialSelection.notificationPageKey: DashboardSettingsInitialSelection.lanPageValue
            ])
            await session.wait(2.6)
        },
        cleanUp: closeSheet
    )

    // MARK: Automate

    /// An empty sample tab for graph-only clips, so tile nodes don't crowd the graph.
    private static let emptyAutomationTab = DashboardTab(name: "Sample Service", tiles: [])

    /// Adds a node with the Add Node picker: search, then Return for the first match.
    private static func addNode(_ session: TutorialCaptureSession, search: String, typing: Double = 0.1) async {
        session.post(Notification.Name("Relay.GraphAddNodeRequested"))
        await session.wait(0.7)
        await session.type(search, interval: typing)
        await session.wait(0.6)
        session.pressReturn()
        await session.wait(0.9)
    }

    /// Canvas → Automation, then Add Node: search "osc receive" and add the trigger.
    static let automationBasics = TutorialStoryboard(
        id: "automation-basics",
        prepare: canvasScene(),
        perform: { session in
            await session.wait(0.4)
            await session.tap(.anchorUnit("root.graphToggle", CGPoint(x: 0.75, y: 0.5)))
            await session.wait(1.4)
            await session.tap(.anchor("root.addButton"))
            await session.wait(0.5)
            if session.point(for: .anchor("addMenu.addNode")) == nil {
                session.post(Notification.Name("Relay.GraphAddNodeRequested"))
            } else {
                await session.tap(.anchor("addMenu.addNode"))
            }
            await session.wait(0.8)
            await session.type("osc receive", interval: 0.09)
            await session.wait(0.7)
            session.pressReturn()
            await session.wait(1.6)
        }
    )

    /// Two nodes placed off camera; the clip drags a wire from one's output to the other.
    static let wiring = TutorialStoryboard(
        id: "wiring",
        prepare: { session in
            session.post(.dashboardCanvasViewRequested)
            session.command(.loadDemo([emptyAutomationTab]))
            await session.wait(0.6)
            session.post(.dashboardAutomationViewRequested)
            await session.wait(1.2)
            session.forgetGraphNodes()
            await addNode(session, search: "osc receive", typing: 0.02)
            let first = Set(session.graphNodeFrames().keys)
            await addNode(session, search: "show notification", typing: 0.02)
            await session.wait(0.5)
            let frames = session.graphNodeFrames()
            guard let triggerKey = first.first, let trigger = frames[triggerKey],
                  let actionKey = frames.keys.first(where: { $0 != triggerKey }),
                  let action = frames[actionKey] else {
                session.log("Wiring: nodes not found (\(frames.count))")
                return
            }
            // Trigger on the left, action to its right with a gap for the wire.
            await session.drag(from: .point(CGPoint(x: trigger.midX, y: trigger.minY + 18)),
                               by: CGSize(width: 90 - trigger.minX, height: 200 - trigger.minY), duration: 0.2)
            await session.drag(from: .point(CGPoint(x: action.midX, y: action.minY + 18)),
                               by: CGSize(width: 690 - action.minX, height: 230 - action.minY), duration: 0.2)
            await session.tap(.point(CGPoint(x: 640, y: 720)))
            session.hidePointer()
            await session.wait(0.5)
        },
        perform: { session in
            let frames = session.graphNodeFrames().values.sorted { $0.minX < $1.minX }
            guard frames.count >= 2 else { return }
            let trigger = frames[0], action = frames[1]
            await session.wait(0.4)
            await session.drag(
                // The port's hit area straddles the card's trailing edge.
                from: .point(CGPoint(x: trigger.maxX - 4, y: trigger.midY)),
                // Let go on the input port: the drop target is a strip around the node's left
                // edge, centred vertically. Anywhere else opens the Add Node picker instead.
                to: .point(CGPoint(x: action.minX + 6, y: action.midY)),
                duration: 1.1
            )
            await session.wait(1.6)
        }
    )

    /// The scope popover: This tab gives the tab its own automation; All tabs shares one.
    static let universal = TutorialStoryboard(
        id: "universal",
        prepare: { session in
            session.post(.dashboardCanvasViewRequested)
            session.command(.loadDemo([
                emptyAutomationTab,
                DashboardTab(name: "Stage Display (sample)", tiles: [])
            ]))
            await session.wait(0.6)
            session.post(.dashboardAutomationViewRequested)
            await session.wait(1.0)
        },
        perform: { session in
            await session.wait(0.5)
            await session.tap(.anchor("root.tabs"))
            await session.wait(1.0)
            await session.tap(.view(NSSegmentedControl.self, unit: CGPoint(x: 0.75, y: 0.5)))
            await session.wait(1.6)
            await session.tap(.view(NSSegmentedControl.self, unit: CGPoint(x: 0.25, y: 0.5)))
            await session.wait(1.6)
        },
        cleanUp: { session in
            await session.tap(.point(CGPoint(x: 640, y: 720)))
            await session.wait(0.5)
        }
    )

    // MARK: Connect your gear

    static let externalDevices = TutorialStoryboard(
        id: "external-devices",
        prepare: canvasScene(),
        perform: { session in
            await session.wait(0.4)
            session.post(.openSettingsRequested, userInfo: [
                DashboardSettingsInitialSelection.notificationPageKey: DashboardSettingsInitialSelection.externalDevicesPageValue
            ])
            await session.wait(2.6)
        },
        cleanUp: closeSheet
    )

    /// Shure Overview on the simulator's sample receivers; one pack's battery runs low.
    static let wireless = TutorialStoryboard(
        id: "wireless",
        prepare: { session in
            session.simulator("batt ulxd 3 64")
            session.post(.dashboardCanvasViewRequested)
            session.command(.loadDemo([TutorialDemoContent.wirelessTab()]))
            await session.wait(0.6)
            // Wireless modules only poll in Live mode.
            session.post(Notification.Name("Relay.ToggleLiveModeRequested"))
            // Let the receivers connect and the meters fill before recording.
            await session.wait(4.0)
            session.hidePointer()
        },
        perform: { session in
            await session.wait(1.6)
            session.simulator("batt ulxd 3 8")
            await session.wait(3.4)
        },
        cleanUp: { session in
            session.simulator("batt ulxd 3 64")
            session.post(Notification.Name("Relay.ToggleLiveModeRequested"))
            await session.wait(1.0)
        }
    )

    /// The Variables window, filtered to the sample receivers' values, then searched.
    /// It opens on Wireless so the clip never shows this Mac's clock or time zone.
    static let variables = TutorialStoryboard(
        id: "variables",
        prepare: { session in
            session.post(.dashboardCanvasViewRequested)
            session.command(.loadDemo([TutorialDemoContent.wirelessTab()]))
            await session.wait(0.6)
            // In Live mode the receivers report, so the values are current.
            session.post(Notification.Name("Relay.ToggleLiveModeRequested"))
            await session.wait(3.5)
            session.post(.relayShowSharedValues)
            await session.wait(1.2)
            await session.useWindow(identifierContaining: "shared-values")
            await session.tap(.point(CGPoint(x: 90, y: 381)))
            await session.wait(0.6)
            session.hidePointer()
        },
        perform: { session in
            await session.wait(1.2)
            await session.tap(.point(CGPoint(x: 400, y: 62)))
            await session.type("battery", interval: 0.1)
            await session.wait(2.0)
        },
        cleanUp: { session in
            session.key("w", keyCode: 13, modifiers: .command)
            session.useMainWindow()
            await session.wait(0.5)
            session.post(Notification.Name("Relay.ToggleLiveModeRequested"))
            await session.wait(1.0)
        }
    )

    /// Settings, then "osc" in its search field narrows the sidebar.
    static let settings = TutorialStoryboard(
        id: "settings",
        prepare: canvasScene(),
        perform: { session in
            await session.wait(0.4)
            session.post(.openSettingsRequested)
            await session.wait(1.2)
            await session.tap(.view(NSTextField.self))
            await session.type("osc", interval: 0.18)
            await session.wait(1.6)
        },
        cleanUp: closeSheet
    )
}
#endif
