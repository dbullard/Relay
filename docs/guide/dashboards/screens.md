# Screens: show a tab full screen on another display

Put one tab of your dashboard on another display, such as an SPL meter on a small monitor above the console or a countdown on a confidence monitor. The screen shows the same tiles as the main window and updates with them. You don't need a second copy of Relay.

> [!WARNING]
> Screens carries a Preview badge. It's available in every Mac build and has been tried with an iPad used as a Sidecar display. Try it with your own displays in a rehearsal before you rely on it in a live show.

Screens is for Mac only. On iPad, use [linked computers](../protocols/lan-sharing.md) to show a tab on another device.

## Set up a screen

1. Connect the display to the Mac that runs Relay. An iPad used as a display with Sidecar works too.
2. Open `Relay > Settings` → **Screens**. Each connected display is listed with its size.
3. Next to the display you want, choose a tab from the **Show** menu. The tab opens full screen on that display straight away.

You can also right-click a tab in the tab bar and choose **Show on Screen**, then the display. A tick marks the display already showing that tab, and **Stop Showing** takes it off. Both places change the same setting.

### Know which display is which

Click **Identify** next to a display. Its name appears on that display for a few seconds.

### Fill the display

A screen fits the whole tab on the display and keeps its proportions, so a tab shaped differently from the display gets black bars. To fill the display, click **Size Tab to Fit**. This changes the tab's canvas size to match the display, so check that its tiles still sit where you want them. You can also set the size yourself with **Canvas Size…** in the tab's right-click menu.

### Stop showing a tab

Choose **None** in the display's **Show** menu, or use **Stop Showing** in the tab's **Show on Screen** menu.

## What a screen does

- **It's always live.** Tiles on a screen behave as they do in [Live Mode](live-mode.md), even while the main window is in Edit mode. Buttons, toggles and other controls work, and a press runs once. You can't select, move, resize or edit tiles on a screen.
- **It follows the main window.** Change a tile in the main window and the screen updates. While the main window is in Edit mode, the screen shows **Edit mode on main screen** in the corner.
- **SPL meters keep reading.** An SPL meter shown on a screen keeps measuring when the main window leaves Live Mode or shows another tab. Readings that only the screen is holding on are drawn on the screen, but they don't fire dB triggers or update shared values.
- **Displays stay awake** while any screen is showing.
- **The keyboard does nothing on a screen**, and a screen can't be closed by accident. To close it, choose **None** for that display.
- **Quitting Relay closes every screen.** They open again the next time Relay opens the dashboard.

## Unplugging and moving windows

Each Mac remembers which tab goes on which display, even when a display is unplugged.

- **Unplug a display** and its screen closes. Settings lists it as **(missing)**, with **Not connected. Will reopen when it's plugged in.** Plug it back in and the tab comes back.
- **Move Relay's main window onto a screen's display** and that screen steps aside, because the main window needs the display. Settings shows **Relay's main window is here**. Move the main window back and the screen returns.
- **Delete a tab** that a screen was showing and the screen closes. Settings shows **Tab was deleted**. Choose another tab.
- **Open a different dashboard** and any screen whose tab isn't in it stays closed. Settings shows **Tab is not in this dashboard**. Reopen the first dashboard and the screen comes back.

## Which tabs can go on a screen

Any tab in the open dashboard, including a tab you [edit together](../protocols/lan-sharing.md#edit-a-tab-together) with linked computers. On a shared tab you've set to [View Only](../protocols/lan-sharing.md#only-look-at-a-shared-tab), taps on the screen don't change anything. A tab you're [viewing from another computer](../protocols/lan-sharing.md#view-a-tab) can't go on a screen.

One display shows one tab. The same tab can go on more than one display.

## Troubleshooting

### Settings → Screens says to plug in a screen

Relay sees only one display. Check the cable and that macOS shows the display in `System Settings > Displays`. For an iPad, start Sidecar from the Display menu in Control Center.

### I chose a tab but nothing appears

- Check that the main window isn't on that display. If it is, move it to another display.
- Check the note under the display in `Settings → Screens`. It says why the tab can't show.
- Make sure the dashboard that has the tab is open.

### The tab doesn't fill the display

Click **Size Tab to Fit** next to the display, then check the tiles' positions.

### Something else went wrong

[Open an issue](https://github.com/dbullard/Relay/issues/new/choose) with what you expected, what happened, the kind of display and how it's connected, and whether it happens every time.
