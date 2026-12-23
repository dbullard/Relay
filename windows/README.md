# Relay for Windows

An early version of Relay for Windows. It is a separate app from Relay for Mac and iPad, made to look and work the same, and it opens and saves the same `.relay` dashboards.

## What works

- Home, tabs, the canvas (pan, zoom, grid, snapping, guides), tiles, the inspector, undo, and full-screen Live Mode.
- Modules: Text, Time (clock, countdown, timer), Person, Image and Separator. PCO Rundown shows the copy last saved in the dashboard.

## What isn't here yet

- Automation, Variables, Rosters, Settings, the Setup Wizard, signing in to services, and sharing with other computers.
- Every other module. It shows as a placeholder on Windows. Its settings, and everything else this app doesn't know, stay in the file unchanged.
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
| `tests/Relay.Tests` | Tests for both. Set `RELAY_SCREENSHOTS` to a folder to save pictures of the window. |

## Keeping step with the Mac app

- Copy the Mac app's layout, wording, colors and shortcuts (Command becomes Ctrl) unless Windows works differently.
- Edits are made directly to the file's JSON, so unknown fields survive. Don't replace that with typed models.
- Some Mac types can't be read with a field missing. Write every field of those, and add the new setting to `MadeOnWindows` in the tests, then run them with `RELAY_UPDATE_FIXTURES=1`. The Mac tests open the resulting `RelayTests/Fixtures/made-on-windows.relay`.
- `ModuleLayoutPlan` is a port of the Mac's `DashboardModuleLayoutPlan`. Change both together.
