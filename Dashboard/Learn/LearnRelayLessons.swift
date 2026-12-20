//
//  LearnRelayLessons.swift
//  Relay
//
//  The lessons in the Learn Relay window: what each one teaches, its clip, its shortcuts and
//  where "Show Me" points in the app. Clips are recorded from the real app by
//  Tools/TutorialCapture/capture-tutorial-media.sh.
//

import Foundation

/// A group of lessons shown together in the sidebar (ui-rules U4: a few small chunks).
struct LearnChapter: Identifiable, Equatable {
    let id: String
    let title: String
    let systemImage: String
    let lessons: [LearnLesson]
}

/// A keyboard shortcut shown on a lesson (N2). Mac only: iPad lessons leave them out.
struct LearnShortcut: Equatable, Hashable {
    let keys: String
    let action: String
}

/// Which side of the dashboard a "Show Me" target lives on.
enum LearnDashboardView: Equatable {
    case canvas
    case automation
}

/// What "Show Me" does for a lesson.
enum LearnShowMe: Equatable {
    /// Closes Learn Relay and spotlights a control in place, with a short caption beside it.
    case spotlight(anchorID: String, view: LearnDashboardView, title: String, message: String)
    /// Opens a Settings page.
    case settings(LearnSettingsPage)
    /// Opens the Variables window.
    case variables

    var buttonTitle: String {
        switch self {
        case .spotlight: return "Show Me"
        case .settings(let page): return "Open \(page.title)"
        case .variables: return "Open Variables"
        }
    }
}

/// Settings pages a lesson can open. Raw values match `DashboardSettingsInitialSelection`'s
/// notification page values.
enum LearnSettingsPage: String, Equatable {
    case general
    case externalDevices
    case lan

    var title: String {
        switch self {
        case .general: return "Settings"
        case .externalDevices: return "External Devices"
        case .lan: return "Linked Computers"
        }
    }
}

struct LearnLesson: Identifiable, Equatable {
    let id: String
    let title: String
    /// One or two sentences: what this is and why it matters.
    let summary: String
    /// Numbered steps, at most four.
    let steps: [String]
    let shortcuts: [LearnShortcut]
    let showMe: LearnShowMe?
    /// Describes the clip for VoiceOver and for anyone who can't watch it.
    let clipDescription: String

    var clipResourceName: String { "learn-\(id)" }
    var posterResourceName: String { "learn-\(id)-poster" }
}

// MARK: - Platform wording

enum LearnCopy {
#if os(macOS)
    static let click = "Click"
    static let doubleClick = "Double-click"
    static let multiSelect = "Shift-click tiles, or drag across empty canvas, to select several"
    static let showsShortcuts = true
#else
    static let click = "Tap"
    static let doubleClick = "Double-tap"
    static let multiSelect = "Drag across empty canvas to select several tiles"
    static let showsShortcuts = false
#endif
}

// MARK: - Catalog

enum LearnRelayCatalog {
    static let chapters: [LearnChapter] = [build, run, automate, connect]

    static var allLessons: [LearnLesson] { chapters.flatMap(\.lessons) }

    static func lesson(id: String) -> LearnLesson? {
        allLessons.first { $0.id == id }
    }

    static func chapter(containing lessonID: String) -> LearnChapter? {
        chapters.first { chapter in chapter.lessons.contains { $0.id == lessonID } }
    }

    /// The lesson after `id` across chapters, if any.
    static func lesson(after id: String) -> LearnLesson? {
        let lessons = allLessons
        guard let index = lessons.firstIndex(where: { $0.id == id }), index + 1 < lessons.count else { return nil }
        return lessons[index + 1]
    }

    static func lesson(before id: String) -> LearnLesson? {
        let lessons = allLessons
        guard let index = lessons.firstIndex(where: { $0.id == id }), index > 0 else { return nil }
        return lessons[index - 1]
    }

    // MARK: Build a dashboard

    static let build = LearnChapter(
        id: "build",
        title: "Build a Dashboard",
        systemImage: "square.grid.2x2",
        lessons: [
            LearnLesson(
                id: "tiles-and-modules",
                title: "Tiles and modules",
                summary: "Everything on a dashboard lives in a tile. A tile holds one or more modules: a clock, notes, a Planning Center rundown, wireless status and more.",
                steps: [
                    "\(LearnCopy.click) + at the bottom right and choose Add Tile.",
                    "Search or browse the catalog and pick a module. The Inspector opens so you can set it up.",
                    "Drag the tile into place, and drag any edge or corner to resize it.",
                    "Add more modules to the same tile with Add Module in the Inspector."
                ],
                shortcuts: [
                    LearnShortcut(keys: "⌘D", action: "Duplicate"),
                    LearnShortcut(keys: "⌫", action: "Delete"),
                    LearnShortcut(keys: "⌘Z", action: "Undo")
                ],
                showMe: .spotlight(
                    anchorID: "root.addButton",
                    view: .canvas,
                    title: "Add tiles here",
                    message: "\(LearnCopy.click) + to add a tile or a guide."
                ),
                clipDescription: "The + button is clicked and Add Tile opens the module catalog. \"text\" is typed and Text is picked, so a new tile appears with the Inspector open. The tile is dragged under the Run of Show tile and widened from its corner."
            ),
            LearnLesson(
                id: "arrange-tiles",
                title: "Arrange the canvas",
                summary: "Line tiles up quickly instead of nudging them by hand.",
                steps: [
                    "\(LearnCopy.multiSelect). A layout bar appears above them.",
                    "Use the bar to snap a tile to half, a third or a quarter of the canvas, or to fill the space selected tiles cover with an even grid.",
                    "Hold Option while dragging to drop a tile into a region of the canvas.",
                    "Group tiles that belong together so they move as one."
                ],
                shortcuts: [
                    LearnShortcut(keys: "⌘G", action: "Group"),
                    LearnShortcut(keys: "⌘⇧H", action: "Hide or show"),
                    LearnShortcut(keys: "⌘⇧'", action: "Snap to grid"),
                    LearnShortcut(keys: "⌘;", action: "Guides")
                ],
                showMe: nil,
                clipDescription: "A selection box is dragged around three tiles and the layout bar appears above them. Fill Horizontally turns them into three equal columns in the space they cover."
            ),
            LearnLesson(
                id: "inspector",
                title: "Edit with the Inspector",
                summary: "The Inspector edits whatever tile is selected: its modules on one tab, its look on the other.",
                steps: [
                    "Select a tile and \(LearnCopy.click.lowercased()) Inspector at the top right, or \(LearnCopy.doubleClick.lowercased()) the tile.",
                    "Modules: add, reorder or remove modules, and set each one up.",
                    "Formatting: background, corner radius, text size and colour for the whole tile."
                ],
                shortcuts: [],
                showMe: .spotlight(
                    anchorID: "root.inspectorButton",
                    view: .canvas,
                    title: "Inspector",
                    message: "Select a tile, then \(LearnCopy.click.lowercased()) here to edit it."
                ),
                clipDescription: "The Stage Notes tile is double-clicked and the Inspector opens on its Modules tab. Then the Formatting tab is chosen."
            ),
            LearnLesson(
                id: "tabs-overview",
                title: "Tabs, Overview and search",
                summary: "Each tab is its own canvas. Use tabs for different roles or parts of the service, and find any tile in seconds.",
                steps: [
                    "Add a tab with + next to the tab name, and switch tabs from the same menu.",
                    "Tile Overview, at the top left, lists every tile on the tab. Search it or jump straight to a tile.",
                    LearnCopy.showsShortcuts
                        ? "Press ⌘K to search any command, tab or tile."
                        : "Use the command palette to search any command, tab or tile."
                ],
                shortcuts: [
                    LearnShortcut(keys: "⌘T", action: "New tab"),
                    LearnShortcut(keys: "⌘[  ⌘]", action: "Previous / next tab"),
                    LearnShortcut(keys: "⌘K", action: "Command palette")
                ],
                showMe: .spotlight(
                    anchorID: "root.tabs",
                    view: .canvas,
                    title: "Tabs",
                    message: "\(LearnCopy.click) the tab name to switch tabs or add one."
                ),
                clipDescription: "⌘K opens the command palette. Typing \"stage display\" switches to that tab, then ⌘K and \"run of show\" jump back to the Run of Show tile on the first tab."
            )
        ]
    )

    // MARK: Run the show

    static let run = LearnChapter(
        id: "run",
        title: "Run the Show",
        systemImage: "play.circle",
        lessons: [
            LearnLesson(
                id: "live-mode",
                title: "Go live",
                summary: "Live Mode hides the editing controls so the dashboard reads cleanly from across the room. Modules keep updating.",
                steps: [
                    "\(LearnCopy.click) Live in the toolbar when the dashboard is ready.",
                    "To switch tabs or leave, open the live menu from the small handle at the top centre of the screen.",
                    "\(LearnCopy.click) Live again to go back to editing."
                ],
                shortcuts: [
                    LearnShortcut(keys: "⌘L", action: "Live Mode"),
                    LearnShortcut(keys: "⌃⌘H", action: "Hold or resume automations"),
                    LearnShortcut(keys: "⌃⌘F", action: "Leave full screen")
                ],
                showMe: .spotlight(
                    anchorID: "root.liveMode",
                    view: .canvas,
                    title: "Live",
                    message: "\(LearnCopy.click) Live when you're ready for the service."
                ),
                clipDescription: "Live is clicked: the toolbar, grid and editing controls disappear, leaving only the tiles."
            ),
            LearnLesson(
                id: "lan-sharing",
                title: "Share tabs on your network",
                summary: "Show a tab on other screens without copying files around.",
                steps: [
                    "Turn on Work with other Relay computers in Settings › Linked Computers, then link the other computer.",
                    "Web browser: turn on Settings › Web Browser to open a tab read-only in any web browser on the network.",
                    "To edit a tab together, right-click it and choose Share This Tab for Editing.",
                    "On the other computer, use Other Computers in the tab bar to edit a shared tab together, view a tab or copy it.",
                    "To only look at a shared tab, right-click it and choose View Only on This Computer.",
                    "When you link two computers, approve the request on the other one."
                ],
                shortcuts: [],
                showMe: .settings(.lan),
                clipDescription: "Settings opens on the Linked Computers page, showing the sharing switch, the linked computers and the ones on the network."
            )
        ]
    )

    // MARK: Automate

    static let automate = LearnChapter(
        id: "automate",
        title: "Automate",
        systemImage: "point.3.connected.trianglepath.dotted",
        lessons: [
            LearnLesson(
                id: "automation-basics",
                title: "Triggers, sources and actions",
                summary: "Automation makes Relay react on its own: when something happens, do something else. No code.",
                steps: [
                    "Switch to Automation at the top of the window. By default one graph runs for every tab.",
                    "Triggers start a flow: an OSC or MIDI message, a time, a button tile, a console event.",
                    "Sources feed in values. Actions do the work: send OSC, recall a scene, change tabs.",
                    "\(LearnCopy.doubleClick) the empty graph, or use Add Node, to place a node."
                ],
                shortcuts: [
                    LearnShortcut(keys: "⌘1", action: "Canvas"),
                    LearnShortcut(keys: "⌘2", action: "Automation")
                ],
                showMe: .spotlight(
                    anchorID: "root.graphToggle",
                    view: .canvas,
                    title: "Automation",
                    message: "Switch between your layout and its automation here."
                ),
                clipDescription: "The view flips from Canvas to Automation. Add Node opens the node picker, \"osc receive\" is typed and an OSC Receive trigger is placed on the graph."
            ),
            LearnLesson(
                id: "wiring",
                title: "Connect nodes",
                summary: "Wires carry a trigger or a value from one node to the next. Flows run left to right.",
                steps: [
                    "Drag from a node's output port, on its right edge, onto another node.",
                    "A red ring on a node means a link it can't use, such as a source a console can't accept. Hover it to see why.",
                    "Select a wire and press Delete to remove it.",
                    "Test one path at a time before you rely on it in a service."
                ],
                shortcuts: [
                    LearnShortcut(keys: "⌘D", action: "Duplicate nodes"),
                    LearnShortcut(keys: "⌫", action: "Delete")
                ],
                showMe: nil,
                clipDescription: "A wire is dragged from the output port of an OSC Receive trigger onto a Notify action, and the connection appears between them."
            ),
            LearnLesson(
                id: "variables",
                title: "Variables and shared values",
                summary: "Define a value once and use it everywhere: in text, in automations, on every dashboard on this Mac.",
                steps: [
                    "Open the Variables window from the Window menu.",
                    "Suggested variables come from your gear, like each wireless channel's battery, RF and audio level.",
                    "Pick a category or type in the search field to narrow the list.",
                    "Add your own with New Variable, then use them in Text modules and automations."
                ],
                shortcuts: [LearnShortcut(keys: "⌃⌘V", action: "Variables")],
                showMe: .variables,
                clipDescription: "The Variables window shows the Wireless category, with each sample receiver's channels. \"battery\" is typed in the search field and the list narrows to each channel's battery level."
            ),
            LearnLesson(
                id: "universal",
                title: "All tabs or this tab",
                summary: "Tabs share one automation unless you say otherwise, so a console cue fires whichever tab is showing. Give a tab its own when it needs to behave differently.",
                steps: [
                    "In Automation, \(LearnCopy.click.lowercased()) the tab name in the toolbar.",
                    "All tabs: every tab runs the same automation, and edits change it everywhere.",
                    "This tab: the tab gets its own automation. Other tabs are unaffected.",
                    "The list under the switch shows which tabs share and which have their own."
                ],
                shortcuts: [],
                showMe: .spotlight(
                    anchorID: "root.tabs",
                    view: .automation,
                    title: "Graph scope",
                    message: "Choose whether this tab shares the automation or has its own."
                ),
                clipDescription: "In Automation, the tab name is clicked and the scope popover opens on All tabs. This tab is chosen and the graph now runs only on Sample Service, then All tabs is chosen again."
            )
        ]
    )

    // MARK: Connect your gear

    static let connect = LearnChapter(
        id: "connect",
        title: "Connect Your Gear",
        systemImage: "cable.connector",
        lessons: [
            LearnLesson(
                id: "external-devices",
                title: "Add consoles and wireless",
                summary: "Audio consoles and Shure or Sennheiser receivers are set up once, on this Mac, and every dashboard can use them.",
                steps: [
                    "Open Settings › External Devices.",
                    "Scan the network to find consoles and receivers, or add one by its address.",
                    "Give each device a clear name. That name shows up in modules, variables and automation."
                ],
                shortcuts: [LearnShortcut(keys: "⌘,", action: "Settings")],
                showMe: .settings(.externalDevices),
                clipDescription: "Settings opens on External Devices, listing a sample Sennheiser receiver and two sample Shure receivers, with Scan Network and + at the top."
            ),
            LearnLesson(
                id: "wireless",
                title: "Monitor wireless",
                summary: "See every mic and in-ear pack at a glance during the service.",
                steps: [
                    "Add a Shure or Sennheiser module to a tile and choose the device and channels.",
                    "Readings update in Live mode. Each channel shows its frequency, battery and RF.",
                    "A low battery or lost signal turns the channel yellow or red and moves it to the top.",
                    "Wireless readings are also variables, so automations can react to them."
                ],
                shortcuts: [],
                showMe: nil,
                clipDescription: "In Live mode, a Shure Overview tile lists eight sample mic channels with frequency, battery and RF. One pack's battery drops to 8%, and its channel turns red and moves to the top as Critical."
            ),
            LearnLesson(
                id: "settings",
                title: "Find any setting",
                summary: "Settings is grouped into General, Connections, Network and Advanced.",
                steps: [
                    "Open Settings from the Relay menu or the ⋯ menu in the toolbar.",
                    "Type in the search field to find a page by what it controls, like \"osc\" or \"theme\".",
                    "Help & Diagnostics exports logs and opens a prefilled bug report."
                ],
                shortcuts: [LearnShortcut(keys: "⌘,", action: "Settings")],
                showMe: .settings(.general),
                clipDescription: "Settings opens. \"osc\" is typed into the search field and the sidebar narrows to the MIDI, OSC & Timecode page."
            )
        ]
    )
}
