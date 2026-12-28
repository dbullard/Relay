namespace Relay.Desktop;

/// <summary>A group of lessons shown together in Learn Relay.</summary>
public sealed record LearnChapter(string Title, string Icon, IReadOnlyList<LearnLesson> Lessons);

/// <param name="Id">Also names the clip in Assets/Learn, and is how a watched lesson is remembered.</param>
/// <param name="ClipDescription">For screen readers, and for anyone who can't watch the clip.</param>
public sealed record LearnLesson(string Id, string Title, string Summary, IReadOnlyList<string> Steps, IReadOnlyList<(string Keys, string Action)> Shortcuts, ShowMe? ShowMe, string ClipDescription);

/// <summary>The controls a lesson can point at.</summary>
public enum LearnTarget { AddButton, InspectorButton, Tabs, LiveMode, Views }

/// <summary>What a lesson's button on the left does.</summary>
public abstract record ShowMe(string ButtonTitle, string Icon, string Tip)
{
    /// <summary>Closes Learn Relay and points out a control in place.</summary>
    public sealed record Spotlight(LearnTarget Target, string Title, string Message) : ShowMe("Show Me", Icons.Target, "Close Learn Relay and point out this control");
    public sealed record Settings(string Page, string Name) : ShowMe($"Open {Name}", Icons.Gear, $"Close Learn Relay and open {Name}");
    public sealed record Variables() : ShowMe("Open Variables", NodeIcons.Hash, "Close Learn Relay and open the Variables window");
}

/// <summary>
/// The lessons, in the order of the Mac's LearnRelayLessons.swift and with its words, except where Relay for Windows
/// works differently. Its lesson on giving a tab its own automation isn't here, because this app can't switch that yet.
/// The clips are the Mac's recordings.
/// </summary>
public static class LearnLessons
{
    public static readonly IReadOnlyList<LearnChapter> Chapters =
    [
        new("Build a Dashboard", Icons.Grid,
        [
            new("tiles-and-modules", "Tiles and modules",
                "Everything on a dashboard lives in a tile. A tile holds one or more modules: a clock, notes, a Planning Center rundown, wireless status and more.",
                [
                    "Click + at the bottom right and choose Add Tile. The Inspector opens so you can set it up.",
                    "Click Add Module in the Inspector, then search or browse the catalog and pick one.",
                    "Drag the tile into place, and drag any edge or corner to resize it.",
                    "Add more modules to the same tile with Add Module.",
                ],
                [("Ctrl+D", "Duplicate"), ("Delete", "Delete"), ("Ctrl+Z", "Undo")],
                new ShowMe.Spotlight(LearnTarget.AddButton, "Add tiles here", "Click + to add a tile or a guide."),
                "The + button is clicked and Add Tile opens the module catalog. “text” is typed and Text is picked, so a new tile appears with the Inspector open. The tile is dragged under the Run of Show tile and widened from its corner."),
            new("arrange-tiles", "Arrange the canvas",
                "Line tiles up quickly instead of nudging them by hand.",
                [
                    "Shift-click tiles, or drag across empty canvas, to select several.",
                    "Right-click them and use Arrange to align them, match their sizes, or fill the space they cover evenly.",
                    "Hold Alt while dragging a tile to an edge or corner to fill that part of the canvas. For an exact half, third or quarter, use the size button under a selected tile.",
                    "Group tiles that belong together so they move as one.",
                ],
                [("Ctrl+G", "Group"), ("Ctrl+Shift+H", "Hide or show"), ("Ctrl+Shift+'", "Snap to grid"), ("Ctrl+;", "Guides")],
                null,
                "A selection box is dragged around three tiles. Fill Horizontally turns them into three equal columns in the space they cover."),
            new("inspector", "Edit with the Inspector",
                "The Inspector edits whatever tile is selected: its modules on one tab, its look on the other.",
                [
                    "Select a tile and click Show Inspector at the top right, or double-click the tile.",
                    "Modules: add, reorder or remove modules, and set each one up.",
                    "Formatting: background, corner radius, text size and color for the whole tile.",
                ],
                [("Ctrl+Alt+I", "Inspector")],
                new ShowMe.Spotlight(LearnTarget.InspectorButton, "Inspector", "Select a tile, then click here to edit it."),
                "The Stage Notes tile is double-clicked and the Inspector opens on its Modules tab. Then the Formatting tab is chosen."),
            new("tabs-overview", "Tabs, tile list and search",
                "Each tab is its own canvas. Use tabs for different roles or parts of the service, and find any tile in seconds.",
                [
                    "Click a tab at the top to switch to it, and New Tab to add one. Right-click a tab to rename or delete it.",
                    "The sidebar button, at the top left, lists every tile on the tab. Search it or jump straight to a tile.",
                    "Press Ctrl+K to search for any command.",
                ],
                [("Ctrl+T", "New tab"), ("Ctrl+[", "Previous tab"), ("Ctrl+]", "Next tab"), ("Ctrl+K", "Command palette")],
                new ShowMe.Spotlight(LearnTarget.Tabs, "Tabs", "Click a tab to switch to it. Double-click it to rename it."),
                "The command palette opens. Typing “stage display” switches to that tab, then “run of show” jumps back to the Run of Show tile on the first tab."),
        ]),
        new("Run the Show", Icons.PlaySquare,
        [
            new("live-mode", "Go live",
                "Live Mode hides the editing controls so the dashboard reads cleanly from across the room. Modules keep updating.",
                [
                    "Click Live in the toolbar when the dashboard is ready.",
                    "To switch tabs, move the pointer to the small handle at the top center of the screen. The toolbar comes back.",
                    "Click Live again, or press Esc, to go back to editing.",
                ],
                [("Ctrl+L", "Live Mode"), (AutomationControls.HoldKeys, "Hold or resume automations")],
                new ShowMe.Spotlight(LearnTarget.LiveMode, "Live", "Click Live when you’re ready for the service."),
                "Live is clicked: the toolbar, grid and editing controls disappear, leaving only the tiles."),
            new("lan-sharing", "Share tabs on your network",
                "Show a tab on other screens without copying files around.",
                [
                    "Turn on Work with other Relay computers in Settings › Linked Computers, then link the other computer. It can be a Mac or a PC.",
                    "When you link two computers, approve the request on the other one.",
                    "To edit a tab together, right-click it and choose Share This Tab for Editing.",
                    "On the other computer, use Other Computers in the toolbar to edit a shared tab together, view a tab or copy it.",
                    "To only look at a shared tab, right-click it and choose View Only on This Computer.",
                ],
                [],
                new ShowMe.Settings("Linked Computers", "Linked Computers"),
                "Settings opens on the Linked Computers page, showing the sharing switch, the linked computers and the ones on the network."),
        ]),
        new("Automate", Icons.Swap,
        [
            new("automation-basics", "Triggers, sources and actions",
                "Automation makes Relay react on its own: when something happens, do something else. No code.",
                [
                    "Switch to Automation at the top of the window. One board runs for every tab.",
                    "Triggers start a flow: an OSC or MIDI message, a time, a button tile, a console event.",
                    "Sources feed in values. Actions do the work: send OSC, recall a scene, change tabs.",
                    "Double-click the empty board, or use Add Node, to place a node.",
                ],
                [("Ctrl+1", "Canvas"), ("Ctrl+2", "Automation")],
                new ShowMe.Spotlight(LearnTarget.Views, "Automation", "Switch between your layout and its automation here."),
                "The view flips from Canvas to Automation. Add Node opens the node picker, “osc receive” is typed and an OSC Receive trigger is placed on the board."),
            new("wiring", "Connect nodes",
                "Links carry a trigger or a value from one node to the next. Flows run left to right.",
                [
                    "Drag from a node’s output port, on its right edge, onto another node.",
                    "If two nodes can’t be linked, such as a source a console can’t accept, Relay says why.",
                    "Select a link and press Delete to remove it.",
                    "Test one path at a time before you rely on it in a service.",
                ],
                [("Ctrl+D", "Duplicate nodes"), ("Delete", "Delete")],
                null,
                "A link is dragged from the output port of an OSC Receive trigger onto a Notify action, and the connection appears between them."),
            new("variables", "Variables and shared values",
                "Define a value once and use it everywhere: in text, in automations, on every dashboard on this PC.",
                [
                    "Open the Variables window from the ⋯ menu in the toolbar.",
                    "Suggested variables come from your gear, like each wireless channel’s battery, RF and audio level.",
                    "Pick a category or type in the search field to narrow the list.",
                    "Add your own with New Variable, then use them in Text modules and automations.",
                ],
                [("Ctrl+Alt+Shift+V", "Variables")],
                new ShowMe.Variables(),
                "The Variables window shows the Wireless category, with each sample receiver’s channels. “battery” is typed in the search field and the list narrows to each channel’s battery level."),
        ]),
        new("Connect Your Gear", Icons.Wireless,
        [
            new("external-devices", "Add consoles and wireless",
                "Audio consoles and Shure or Sennheiser receivers are set up once, on this PC, and every dashboard can use them.",
                [
                    "Open Settings › External Devices.",
                    "Scan the network to find consoles and receivers, or add one by its address.",
                    "Give each device a clear name. That name shows up in modules, variables and automation.",
                ],
                [("Ctrl+,", "Settings")],
                new ShowMe.Settings("External Devices", "External Devices"),
                "Settings opens on External Devices, listing a sample Sennheiser receiver and two sample Shure receivers, with Scan Network and + at the top."),
            new("wireless", "Monitor wireless",
                "See every mic and in-ear pack at a glance during the service.",
                [
                    "Add a Shure or Sennheiser module to a tile and choose the device and channels.",
                    "Readings update in Live Mode. Each channel shows its frequency, battery and RF.",
                    "A low battery or lost signal turns the channel yellow or red and moves it to the top.",
                    "Wireless readings are also variables, so automations can react to them.",
                ],
                [],
                null,
                "In Live Mode, a Shure Overview tile lists eight sample mic channels with frequency, battery and RF. One pack’s battery drops to 8%, and its channel turns red and moves to the top as Critical."),
            new("settings", "Find any setting",
                "Settings is grouped into General, Connections and Network.",
                [
                    "Open Settings from the ⋯ menu in the toolbar.",
                    "Type in the search field to find a page by what it controls, like “osc” or “photos”.",
                    "What you connect stays on this PC, and passwords are encrypted for your Windows account.",
                ],
                [("Ctrl+,", "Settings")],
                new ShowMe.Settings("General", "Settings"),
                "Settings opens. “osc” is typed into the search field and the sidebar narrows to the MIDI, OSC & Timecode page."),
        ]),
    ];

    public static readonly IReadOnlyList<LearnLesson> All = [.. Chapters.SelectMany(c => c.Lessons)];

    public static LearnLesson? Find(string? id) => All.FirstOrDefault(l => l.Id == id);
}
