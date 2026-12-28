# Relay for Windows

An early version of Relay for Windows. It is a separate app from Relay for Mac and iPad, made to look and work the same, and it opens and saves the same `.relay` dashboards.

## What works

- The Setup Wizard, from Home or New from Setup Wizard… in the menu: sign in to services, find devices on the network, and build a first dashboard from them.
- Learn Relay, from the ⋯ menu: 12 short lessons with clips, and Show Me to point out a control in place. A small card offers it with your first dashboard. The clips were recorded on a Mac.
- Home, tabs, the canvas (pan, zoom, grid, snapping, guides), tiles, the inspector, undo, and full-screen Live Mode.
- Selecting several tiles: Shift-click, drag a box on empty canvas, or Ctrl+A. They move, resize, copy, hide and take formatting together. Tile groups, the Arrange commands and preset sizes work too, and a tile dragged to an edge fills that part of the canvas. Pan with the scroll wheel or by dragging with the middle button.
- Light and dark, following Windows or set under Settings › General. The canvas stays black, as on the Mac.
- Modules: Text, with fonts, colors and spacing for single words; Time (clock, countdown, timer); Person, typed in or chosen from Planning Center; Image, HEIC photos included; and Separator.
- Planning Center: sign in under Settings, choose a tab's service, plan, times and teams in Tab Settings, and move on to the next plan each week. See [the setup guide](../docs/INTEGRATIONS.md#planning-center-pco).
- PCO Rundown, with the Mac's columns, layout and leader settings, and a highlight on the current LIVE item. Columns can be dragged by their headings, My Notes can be written in Live Mode, and leader photos can come from a folder on this PC. Without a connection it keeps showing the last copy and says so.
- Planning Center LIVE: the current item, its countdown, what's next and the service clock. Relay only reads from Planning Center; it never changes a plan or moves LIVE.
- ProPresenter: current and next slides, timers, the video countdown and messages, over the web or TCP, whichever it answers.
- Resolume: every layer or what's playing, with the time left, for as many Resolume computers as you like.
- Rosters, with import from Excel, CSV and tab-separated text, and the Picker and Roster Team Assignments modules that read them.
- PCO Team Assignments, with each person's status, times, photo and gear, and an editor for giving gear to positions and people.
- Shure and Sennheiser wireless: one channel to a tile, or Shure Overview for all of them, with battery checks against the service, frequency conflicts, chargers, alerts and a history of the last 12 hours that exports to CSV. Alerts show in Relay's window with a sound, not as Windows notifications.
- Console Meters for X32, M32, WING, DiGiCo and KLANG, and KLANG Cue. KLANG's own channel levels and mutes are under Settings › External Devices, where you also choose what Relay may change on each processor. Nothing here has been checked on a real console, processor or receiver yet.
- Scan Network under Settings › External Devices finds Shure, Sennheiser, KLANG and most consoles, and Settings › ProPresenter lists the ones it finds. DiGiCo iPad Sharing lets a DiGiCo iPad and Relay use one console together. All of this has only met stand-ins so far, not a real network.
- SPL Meter, RTA and Spectrograph from this PC's audio inputs, with calibration and SPL logging to CSV under Settings › Audio Inputs.
- Timecode from MIDI, from sound (SMPTE LTC) or from a linked computer. Relay can share its timecode with linked computers and send it out as MIDI timecode, and PCO Rundown can follow it.
- DAW Transport for Pro Tools and other DAWs that speak HUI. A DAW on a Mac can be reached over network MIDI: connect to the Mac under Settings › MIDI, OSC & Timecode, or turn on Let others connect there and start it from the Mac. One on the same PC needs a virtual MIDI cable, since Windows apps can't make MIDI ports. Neither network MIDI nor sending timecode has been checked with a real Mac or DAW yet.
- Music Player, for the Spotify and Apple Music apps on this PC, or Spotify on another computer after a sign-in. YouTube Stream Monitor, for your channel's live broadcasts. Neither has been checked with the real apps and services yet. See [the setup guide](../docs/INTEGRATIONS.md#spotify).
- NDI Feed, two at a time, once NDI's own [runtime](http://ndi.link/NDIRedistV6) is on the PC. Its license doesn't let Relay include it. Not checked with a real source yet.
- Live Transcription, in English or one of 27 other languages, on this PC and without a cloud service. It needs a speech model, which Relay downloads once from Settings › Audio Inputs, and Word Triggers can start automations from what's said. Not checked with a real microphone yet.
- Webpage, drawn with the Edge WebView2 that comes with Windows, and Document, for PDFs and Word files (.docx, and .doc from Word 97 on).
- Settings, with a page for each connected system. Connections stay on this PC, and passwords are encrypted for your Windows account.
- Automation View: add, link, arrange and test nodes. Triggers for a click, a key, the time, Live Mode, Planning Center, OSC, MIDI, Button tiles, wireless, a sound level, timecode, a DAW, a music player and ProPresenter; all the utility nodes and Variables; and actions that send OSC, MIDI or a web request, show a notice here or on linked computers, set a variable, control Relay, or send to ProPresenter, Resolume or a music player.
- Automations that change gear: console scenes, mutes, levels, pans, channel names and snapshots, Send to All Consoles, names on Shure and Sennheiser receivers, Vista, Smart Lights, Bitfocus Companion, and KLANG cues, mutes, levels and snapshots. A snapshot's names can be changed one by one, or get the song's key added. KLANG changes are off until you allow them for a processor on this PC. All of this has only been tested against stand-ins, so try it on your own gear before a service.
- Connection alerts in the toolbar: which gear is offline or unsteady, sends that failed, and problems on the devices Bitfocus Companion controls, for the ones you pick under Settings › Companion.
- Variables and Shared Values: Relay's live values in tiles and automations, variables that follow an OSC address or another value, and the Value trigger, which starts an automation when one changes or crosses a number. The Variables window also lists what linked computers share, and a tab from another computer shows that computer's values.
- Sharing tabs with other computers, Mac or Windows. Link them under Settings › Linked Computers, share a tab from its right-click menu, and open others' tabs with Other Computers in the toolbar. You can edit a tab together, view it, or copy it. Linked computers also share variables, timecode, battery names and photos from the person photos folder.
- Shure battery levels in a console's channel names, like “Wes 80%”, set up under Settings › External Devices and the same on every linked computer. It renames channels in Live Mode only, waits while Sandbox Mode or Hold is on, and puts the names back afterwards. Not checked on a real console yet.
- One dashboard open on several linked computers: only one of them runs its automations, as between Macs. The toolbar says which one, and Run Automations Here moves them. Hold Automations works from each of them. Relay warns when their copies have different automations.
- The Button module, Hold Automations, and Sandbox Mode with its log. As on the Mac, automations don't send while Live Mode is off unless Settings › General says so.

## What isn't here yet

- Modules from a newer Relay for Mac show as a placeholder. Their settings, and everything else this app doesn't know, stay in the file unchanged.
- Showing a tab full screen on another display (the Mac's Settings › Screens), and opening a tab in a web browser on the network (Settings › Web Browser).
- Automation History, AI Access, What's New, the Keyboard Shortcuts window, and Help & Diagnostics with its bug report.
- The Mac's choice of speech engine. It's kept in the file for the Mac.
- Giving one tab its own automation. Tabs that got one on a Mac keep and run it, but can't be switched here.
- Sound from NDI, and choosing which network it uses. The Mac's settings for these are kept in the file, but don't change anything there yet either.
- Playlists for the music apps on this PC, which Windows gives no way to list or start. The Spotify account player has them.
- Reading channel names from a dLive or Avantis that asks for an encrypted connection, or from a Yamaha console, to match them with mics. They can be typed.
- Word files from before Word 97, and pictures in a .doc that are drawings (WMF or EMF). HEIC photos need HEVC Video Extensions from the Microsoft Store.
- Different letter spacing within one Text module. All of it gets the most common one, and the file keeps the rest.
- The Insert Variable button in a Text module. Copy a variable from the Variables window and paste it in the text instead.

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
| `tests/Relay.Tests` | Tests for both. Planning Center, gear, MIDI and everything automations send are stand-ins there, and other computers are inside the test; no test sends anything to another computer or looks for one. Set `RELAY_SCREENSHOTS` to a folder to save pictures of the window, and `RELAY_APPEARANCE` to `light` or `dark` to run them in that look. |

## Automations

- `AutomationRuntime` runs the board. Everything that leaves this computer passes through its `Perform` or `RunButton`, which check Hold Automations, Live Mode and Sandbox Mode. Send to gear from there and nowhere else.
- `GearAutomation` joins the runtime to gear. It connects to what linked triggers need in Live Mode only, and lets go when it ends.
- `SnapshotEdits` keeps names typed for a console's snapshots until another dashboard opens, as the Mac does.
- `AutomationRunner` decides whether this computer or a linked one sends, and tells the runtime through `RunnerHold`. It is a port of the Mac's `AutomationRunnerClaim.swift`, and both have to reach the same answer: change them together. Without linked computers this one always sends.
- A new trigger that only this computer gets has to be added to `HeardTrigger`, so it's passed on while another computer sends.
- A board kept on a tab runs on the computer the tab was shared from.
- OSC ports and MIDI inputs are open only while a node on the board uses them. A variable that follows an OSC address opens the main OSC port too.
- KLANG changes go through `KlangControl`, which only lets out what was allowed for that processor on this PC, and logs each one.
- A MIDI destination is saved as a number that differs between computers. One picked on a Mac shows as "Not on this computer" until another is picked. "Default" works on both.
- A shortcut's Command key is Ctrl here, and Option is Alt. The Mac's Control key also becomes Ctrl.

## Keeping step with the Mac app

- Copy the Mac app's layout, wording, colors and shortcuts (Command becomes Ctrl) unless Windows works differently.
- Windows, menus and the sidebar take their colors from `Ui`, which follows light and dark. Tiles and the automation board are always on black, so they use `OnBlack`. Don't keep a `Ui` brush in a static field: it would stay in the look it was made in.
- Text keeps its fonts and colors the way macOS archives them. `RichText` and `AppleArchive` read and write that, and are checked against `RelayTests/Fixtures/rich-text-from-mac.json`, which a Mac wrote.
- Edits are made directly to the file's JSON, so unknown fields survive. Don't replace that with typed models.
- Some Mac types can't be read with a field missing. Write every field of those, and add the new setting to `MadeOnWindows` in the tests, or for an automation node to `AutomationFixtureTests`, then run them with `RELAY_UPDATE_FIXTURES=1`. The Mac tests open the resulting `RelayTests/Fixtures/made-on-windows.relay` and `automation-made-on-windows.relay`.
- `Relay.Core/Gear` reaches other systems, always through `GearNetwork` so tests can stand in for it. Saved connections keep the Mac's fields. Tiles that read the same thing hold one connection (`Shared`), and a `GearView` draws again only when what it shows changes.
- Loading a plan isn't an edit: `StorePlan` leaves undo and the unsaved mark alone. `PcoSnapshot` writes a plan field for field as the Mac does, and `RundownColumns` and `PcoLiveReadout` are checked with the Mac tests' numbers.
- The browser returns from a sign-in by starting Relay again with an `app.relay.pco:` or `app.relay.spotify:` address. That copy hands it to the open one and closes. Google only returns to desktop apps through an address on the PC itself, so for YouTube, Relay listens on `127.0.0.1` until the sign-in ends.
- Live Transcription uses [sherpa-onnx](https://github.com/k2-fsa/sherpa-onnx). `SpeechModel` lists the models with their checksums and licenses. They're too big for the repository, and are never part of a build. The Mac's engines hide some swearing by themselves, and this one doesn't, so the word filters see every word here.
- `LearnLessons` has the words of the Mac's `LearnRelayLessons.swift`, changed where Windows works differently. Its clips are the Mac's, as animated WebP so nothing is needed to play them: `ffmpeg -i learn-<id>.mp4 -vf fps=15 -c:v libwebp_anim -quality 60 -loop 0 <id>.webp`.
- `ModuleLayoutPlan` is a port of the Mac's `DashboardModuleLayoutPlan`. Change both together. So is `Arrangement`, of `RectArrangement`, `TileDistribution` and `DashboardTilePlacement`.
- Sharing speaks the Mac's own protocol, so a change to either side can break the other. `src/Relay.Core/Sharing` names the Mac file each part matches. `SharingContractTests` and the Mac's `WindowsSharingContractTests` check both directions with `RelayTests/Fixtures/sharing-from-windows.json` and `sharing-from-mac.json`; `RELAY_UPDATE_FIXTURES=1` rewrites the first.
- Windows has no Bonjour for apps like this, so `NearbyComputers.cs` and `ServiceAnnouncer.cs` send and read those messages themselves. Windows Firewall has to allow Relay before others can reach it.
