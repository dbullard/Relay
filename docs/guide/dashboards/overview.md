# Building and managing your dashboards in Relay

Learn how Relay dashboards are structured with tabs, tiles, and modules, and how Canvas View relates to Live Mode.

Building a dashboard in Relay means placing tiles on a canvas, filling each tile with modules, and then operating the result in Live Mode during your event.

## How dashboards are structured

- **Tabs**: Separate different areas of responsibility or moments in your workflow.
- **Canvas**: The surface where tiles are placed and arranged.
- **Tiles**: Containers on the canvas that hold one or more modules.
- **Modules**: The actual content or controls shown inside a tile.

## Starting from the home screen

Relay opens to a home screen showing your recent files. From there you can start a new dashboard (choosing a canvas size as you create it), open an existing `.relay` file, or check the **What's New** panel for recent release notes without leaving the app. What's New shows entries only for the version you have installed.

Right-click any recent file to pin it as your startup file — Relay will skip the home screen and open that document automatically the next time you launch.

Use **Close Home** to dismiss the launch screen and return to your dashboard.

You can rerun the [Setup Wizard](../guides/setup-wizard.md) from the `File` menu whenever you add new devices or services.

The home screen sidebar also has a **Quit** button, so you can close Relay without switching to the menu bar. Quit and Close both respond immediately now, even while a dialog is open.

## Creating and saving dashboards

Use `File > New Dashboard` to start fresh and `File > Open Dashboard...` to open an existing `.relay` file. Save with `Command-S`, or use `Save Dashboard As...` when you want a copy with a different name or location.

Once a dashboard has a save location, it autosaves by default — the toolbar shows whether the current document is saving or already saved. The first time autosave triggers, Relay shows a one-time prompt with an inline toggle if you'd rather turn it off; after that it's silent. You can also change this behavior at any time under `Relay > Settings` → **General**.

### When a dashboard has different devices or connections

A dashboard file also carries the devices and connections of the computer that saved it. If they differ from yours, Relay opens the dashboard and then shows what's different. Nothing changes until you choose:

- **Merge** adds what's missing and updates the settings of devices you both have. Addresses and connections you've already set up stay as they are, and nothing is removed.
- **Replace** makes this computer match the file. Devices and saved connections that aren't in the file are removed, and this can't be undone. If the file has no devices, or none of a kind of connection (such as Resolume), yours stay.
- **Keep This Mac As It Is** changes nothing.

Switch between **Merge** and **Replace** to see the list for each. Every device and connection is marked **Remove**, **Update**, **Add** or **Keep**, with the old and new values. Passwords are never shown.

Importing a tab from a linked computer shows the same list.

## Shared values and variables

Define a value once and reuse it across text inputs and automations. See [Shared values and variables](variables.md).

## Keyboard shortcuts

| Shortcut | Action |
| --- | --- |
| `Cmd-N` | New Dashboard |
| `Cmd-O` | Open Dashboard |
| `Cmd-S` | Save Dashboard |
| `Cmd-Shift-S` | Save Dashboard As |
| `Cmd-,` | Settings |
| `Cmd-Q` | Quit Relay |
| `Cmd-1` | Switch to Canvas View |
| `Cmd-2` | Switch to Automation View |
| `Cmd-L` | Toggle Live Mode |
| `Cmd-Ctrl-H` | Hold or resume automations |
| `Cmd-D` | Duplicate — the selected tiles in Canvas View, or the selected nodes in Automation View |
| `Cmd-G` | Group selected tiles |
| `Cmd-Shift-H` | Hide/show selected tiles |
| `Delete` | Delete selected tiles |
| `Cmd-Option-C` / `Cmd-Option-V` | Copy / paste a tile's style |
| `Cmd-'` | Toggle grid |
| `Cmd-Shift-'` | Toggle snap to grid |
| `Cmd-;` | Toggle guides |
| `Cmd-Option-T` | Toggle auto-hide toolbar |
| `Cmd-T` | New tab |
| `Cmd-[` / `Cmd-]` | Select previous / next tab (also `Cmd-Shift-[` / `Cmd-Shift-]` and `Ctrl-Shift-Tab` / `Ctrl-Tab`) |
| `Cmd-Option-[` / `Cmd-Option-]` | Select first / last tab |

## Canvas View vs. Live Mode

Canvas View is for building and editing. Live Mode is for running the dashboard during a real service or event.

- Use Canvas View to add tiles, move them, align them, and change module configuration.
- Use Live Mode when you want a cleaner operating experience with fewer accidental edits.

Canvas panning and zooming stay smooth even on dashboards with lots of tiles, and trackpad pan/zoom gestures no longer get swallowed by scrollable content inside a module.

## Connection health

When something stops answering, a pill appears in the dashboard's toolbar, for example **2 offline · 1 failed**. It covers Shure and Sennheiser receivers, KLANG processors, Resolume (while a Resolume tile is on screen), Companion and the devices it controls, and automation sends that failed, so you see a drop even when the tile that would show it isn't on screen. Click the pill for the list, with the reason for each. Failed sends stay listed until you choose **Clear**, so one that failed overnight is still there in the morning. The pill is hidden while everything is online. Receivers are only listed in Live Mode, because Relay disconnects from them outside it.

Linked computers, ProPresenter, Planning Center LIVE, timecode and consoles aren't covered yet.

## What to read next

- [Tiles](tiles.md) — Learn how to place, size, align, and group content on the canvas.
- [Modules](modules.md) — Choose the right module for each tile and understand what each one is for.
- [NDI Feed](modules/video-presentation.md) — Add network video monitoring with quality tiers and NIC-aware routing.
- [Team Assignments](modules/people-planning.md) — Build focused staffing views from Planning Center or shared rosters.
