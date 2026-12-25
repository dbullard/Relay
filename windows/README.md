# Relay for Windows

An early version of Relay for Windows. It is a separate app from Relay for Mac and iPad, made to look and work the same, and it opens and saves the same `.relay` dashboards.

## What works

- Home, tabs, the canvas (pan, zoom, grid, snapping, guides), tiles, the inspector, undo, and full-screen Live Mode.
- Modules: Text, Time (clock, countdown, timer), Person, Image and Separator.
- Planning Center: sign in under Settings, choose a tab's service, plan, times and teams in Tab Settings, and move on to the next plan each week. See [the setup guide](../docs/INTEGRATIONS.md#planning-center-pco).
- PCO Rundown, with the Mac's columns, layout and leader settings, and a highlight on the current LIVE item. Without a connection it keeps showing the last copy and says so.
- Planning Center LIVE: the current item, its countdown, what's next and the service clock. Relay only reads from Planning Center; it never changes a plan or moves LIVE.
- ProPresenter: current and next slides, timers, the video countdown and messages, over the web or TCP, whichever it answers.
- Resolume: every layer or what's playing, with the time left, for as many Resolume computers as you like.
- Rosters, with import from Excel, CSV and tab-separated text, and the Picker and Roster Team Assignments modules that read them.
- PCO Team Assignments, with each person's status, times, photo and the gear chosen for them on a Mac.
- Webpage, drawn with the Edge WebView2 that comes with Windows, and Document, for PDFs.
- Settings, with a page for each connected system. Connections stay on this PC, and passwords are encrypted for your Windows account.

## What isn't here yet

- Automation, Variables, the other pages of Settings, finding ProPresenter on the network by itself, the Setup Wizard, signing in to other services, and sharing with other computers.
- Every other module. It shows as a placeholder on Windows. Its settings, and everything else this app doesn't know, stay in the file unchanged.
- In PCO Rundown: following timecode, leader photos from a folder, editing My Notes, and dragging columns (their order and widths are set in the inspector).
- Word files in Document. The picture a Mac saved of one still shows. Photos in Apple's HEIC format don't show.
- Choosing who a Person tile shows from Planning Center.
- Selecting several tiles at once, tile groups, and the Arrange commands.
- Tabs linked to another computer are view-only.
- Colors and fonts given to single words in a Text module show plain. Editing that text on Windows removes them.
- The app is always dark. The Mac app can also be light.

## Build

Needs the [.NET 10 SDK](https://dotnet.microsoft.com/download).

```sh
cd windows
dotnet run --project src/Relay.Desktop
dotnet test tests/Relay.Tests
```

It also builds and tests on macOS and Linux, but only Windows is supported. Each pull request that changes `windows/` attaches a `Relay-Windows-x64` download to its Windows check. It isn't signed, so Windows SmartScreen warns before the first launch.

## Layout

| Folder | What's in it |
|---|---|
| `src/Relay.Core` | The dashboard file, editing, undo, layout and time. No UI. |
| `src/Relay.Desktop` | The app, in C# with [Avalonia](https://avaloniaui.net). |
| `tests/Relay.Tests` | Tests for both. Planning Center and gear are stand-ins there; no test uses the network. Set `RELAY_SCREENSHOTS` to a folder to save pictures of the window. |

## Keeping step with the Mac app

- Copy the Mac app's layout, wording, colors and shortcuts (Command becomes Ctrl) unless Windows works differently.
- Edits are made directly to the file's JSON, so unknown fields survive. Don't replace that with typed models.
- Some Mac types can't be read with a field missing. Write every field of those, and add the new setting to `MadeOnWindows` in the tests, then run them with `RELAY_UPDATE_FIXTURES=1`. The Mac tests open the resulting `RelayTests/Fixtures/made-on-windows.relay`.
- `Relay.Core/Gear` reaches other systems, always through `GearNetwork` so tests can stand in for it. Saved connections keep the Mac's fields. Tiles that read the same thing hold one connection (`Shared`), and a `GearView` draws again only when what it shows changes.
- Loading a plan isn't an edit: `StorePlan` leaves undo and the unsaved mark alone. `PcoSnapshot` writes a plan field for field as the Mac does, and `RundownColumns` and `PcoLiveReadout` are checked with the Mac tests' numbers.
- The browser returns from a sign-in by starting Relay again with an `app.relay.pco:` address. That copy hands it to the open one and closes.
- `ModuleLayoutPlan` is a port of the Mac's `DashboardModuleLayoutPlan`. Change both together.
