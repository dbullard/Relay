# Learn Relay clips

The Learn Relay window (Help › Learn Relay…) teaches the app with short looping clips of the
real app. Every clip in `Dashboard/Learn/Media` is recorded by Relay itself from a script, so
re-recording after a UI change is one command:

```bash
Tools/TutorialCapture/capture-tutorial-media.sh
```

It takes two or three minutes: a Debug build, then about ten seconds per lesson. The copy of
Relay comes to the front while it records, because real clicks need a key window. **Don't
type or click until it quits.**

Record a few lessons by id, comma-separated:

```bash
Tools/TutorialCapture/capture-tutorial-media.sh wiring,universal --no-build
```

| Option | |
|---|---|
| `--no-build` | reuse the last Debug build in `$DERIVED_DATA` |
| `--keep` | keep the raw output folder and the app copy for inspection |
| `DERIVED_DATA=…` | derived data folder (default `$TMPDIR/RelayTutorialCaptureDD`) |
| `OUT_DIR=…` | where clips land before they're copied (default `$TMPDIR/RelayTutorialCaptureOut`) |

Each run copies its clips and posters into `Dashboard/Learn/Media`. If you add or rename a
lesson, add its two files to the Relay Mobile exception list in `project.pbxproj` (the
`"Learn/Media/…"` lines next to the other `Learn/` entries), or iPad won't bundle them.

## What it touches, and what it doesn't

- **Your dashboards, recents, defaults and `SharedValues.json` are never used.** The script
  copies the Debug build under its own bundle id (`app.relay.Relay.tutorialcapture`), writes
  a fresh defaults domain for it (first-run prompts off, tutorial hints marked seen) and
  deletes that domain afterwards. Capture runs keep shared values in a temporary file
  (`SharedValueStore` redirects them when `-RelayTutorialCapture` is passed). The script also
  compares `SharedValues.json` before and after, and warns if it changed.
- **No real hardware or network peers.** Wireless data comes from the local simulator in
  `Tools/WirelessSimulator`, which the script starts on 127.0.0.1 for the length of the run.
  `sample_devices.py` keeps three of its receivers and renames them "Sample ULX-D",
  "Sample Axient" and "Sample EW-DX". LAN sharing is off in the copy, so no real Macs on the
  network can appear in a clip.
- **Sample content reads as sample** (ui-rules W1): "Sample Service", "Run of Show (sample)",
  "Stage Display (sample)". The Variables clip opens on the Wireless category so the Mac's
  clock and time zone never appear. Check new posters for anything personal before
  committing them.
- No Screen Recording permission is needed: Relay draws its own window into the movie.

## How a capture works

Launching Relay with `-RelayTutorialCapture <ids|all> -RelayTutorialCaptureOut <dir>` starts
`TutorialCaptureSession` (Debug builds on macOS only). For each storyboard in
`Dashboard/Learn/Capture/TutorialStoryboards.swift` it:

1. runs `prepare`, unrecorded: loads sample tabs, switches view, places nodes;
2. records `perform` with `TutorialWindowRecorder` (HEVC, 1280×800, about 1.4 Mbps) and
   writes the last frame as the poster;
3. runs `cleanUp`, unrecorded, so the next lesson starts clean.

The app quits when every storyboard has run.

### The director

Storyboards drive the app the way a person would, with real `NSEvent` mouse and key events
posted to the app. That way the clip shows what a click really does, and a storyboard breaks
when the UI it teaches changes. A soft white disc is drawn where the pointer is, with a ring
on each click, so clips read the same on Mac and iPad.

```swift
await session.tap(.anchor("root.addButton"))           // a control by its tutorial anchor
await session.tap(.sheetAnchor("catalog.text"))         // an anchor inside a sheet
await session.tap(.view(NSTextField.self))              // the first AppKit view of a class
await session.drag(from: .tile(id, unit: …), by: …)     // a tile, by its id
await session.type("osc receive")                       // keys to whatever has focus
session.key("k", keyCode: 40, modifiers: .command)      // a shortcut (⌘K)
session.simulator("batt ulxd 3 8")                      // a wireless simulator command
```

Targets are found by **tutorial anchors**: `.tutorialAnchor("id")` on a view. In capture runs
every anchor also reports its frame in its own window, so anchors in the Inspector, sheets
and popovers work too. Tiles are found by id (`tileFrame(_:)`), graph nodes by
`graphNodeFrames()`. To find a target while writing a storyboard, add a `probe-…`
storyboard that calls `session.logAnchors()` or `session.logViews(matching: "field")`, and
read the log. Probe clips are never copied into the app.

`session.command(.loadDemo(tabs, pan:))` is the one piece of setup that no control does: it
replaces the document with sample tabs. Everything else goes through the UI or the same
notifications its menus post.

### Things that bit

- A wire must be let go on the target node's **input strip** (its left edge, centred
  vertically), not on the card body. Elsewhere, a drop opens the Add Node picker.
- A drag's events all go to the window that got the press, like a real mouse.
- Shift-click selection reads the hardware modifier state, so posted shift-clicks don't
  extend a selection. Select several tiles with a marquee drag instead.
- Wireless modules only poll in Live mode.
- Sheets and popovers draw their material in the window server, so the recorder draws them
  over a dark backing. Vibrant text comes out slightly dim.
- Sheet clips run at about 10 fps, because snapshotting a sheet is slow. That's fine for
  lessons.
