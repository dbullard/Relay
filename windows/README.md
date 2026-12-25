# Relay for Windows

An early version of Relay for Windows. It is a separate app from Relay for Mac and iPad, made to look and work the same, and it opens and saves the same `.relay` dashboards.

## What works

- Home, tabs, the canvas (pan, zoom, grid, snapping, guides), tiles, the inspector, undo, and full-screen Live Mode.
- Modules: Text, Time (clock, countdown, timer), Person, Image and Separator.
- Planning Center: sign in under Settings, choose a tab's service, plan, times and teams in Tab Settings, and move on to the next plan each week. See [the setup guide](../docs/INTEGRATIONS.md#planning-center-pco).
- PCO Rundown, with the Mac's columns, layout and leader settings, and a highlight on the current LIVE item. Without a connection it keeps showing the last copy and says so.
- Planning Center LIVE: the current item, its countdown, what's next and the service clock. Relay only reads from Planning Center; it never changes a plan or moves LIVE.
- Sharing tabs with other computers, Mac or Windows. Link them under Settings › Linked Computers, share a tab from its right-click menu, and open others' tabs with Other Computers in the toolbar. You can edit a tab together, view it, or copy it.

## What isn't here yet

- Automation, Variables, Rosters, the rest of Settings, the Setup Wizard, and signing in to other services.
- Every other module. It shows as a placeholder on Windows. Its settings, and everything else this app doesn't know, stay in the file unchanged.
- In PCO Rundown: following timecode, leader photos from a folder, editing My Notes, and dragging columns (their order and widths are set in the inspector).
- Choosing who a Person tile shows from Planning Center.
- Selecting several tiles at once, tile groups, and the Arrange commands.
- Between linked computers: variables, timecode, battery names, automations handed from one computer to another, and photos from a person photos folder.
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
| `tests/Relay.Tests` | Tests for both. Planning Center is a stand-in there; other computers are inside the test, so no test needs the network. Set `RELAY_SCREENSHOTS` to a folder to save pictures of the window. |

## Keeping step with the Mac app

- Copy the Mac app's layout, wording, colors and shortcuts (Command becomes Ctrl) unless Windows works differently.
- Edits are made directly to the file's JSON, so unknown fields survive. Don't replace that with typed models.
- Some Mac types can't be read with a field missing. Write every field of those, and add the new setting to `MadeOnWindows` in the tests, then run them with `RELAY_UPDATE_FIXTURES=1`. The Mac tests open the resulting `RelayTests/Fixtures/made-on-windows.relay`.
- Loading a plan isn't an edit: `StorePlan` leaves undo and the unsaved mark alone. `PcoSnapshot` writes a plan field for field as the Mac does, and `RundownColumns` and `PcoLiveReadout` are checked with the Mac tests' numbers.
- The browser returns from a sign-in by starting Relay again with an `app.relay.pco:` address. That copy hands it to the open one and closes.
- `ModuleLayoutPlan` is a port of the Mac's `DashboardModuleLayoutPlan`. Change both together.
- Sharing speaks the Mac's own protocol, so a change to either side can break the other. `src/Relay.Core/Sharing` names the Mac file each part matches. `SharingContractTests` and the Mac's `WindowsSharingContractTests` check both directions with `RelayTests/Fixtures/sharing-from-windows.json` and `sharing-from-mac.json`; `RELAY_UPDATE_FIXTURES=1` rewrites the first.
- Windows has no Bonjour for apps like this, so `NearbyComputers.cs` sends and reads those messages itself. Windows Firewall has to allow Relay before others can reach it.
