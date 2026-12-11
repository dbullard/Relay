# Resolume: see what's playing and fire clips

Show what each Resolume layer is playing, with time left, and fire clips or columns from Automation View.

> [!WARNING]
> The Resolume module and node carry a Preview badge. They are available in every build and have been checked against Resolume Arena 7.29. Test them with your own composition before you rely on them in a live show.

## Setup

1. In Resolume, open **Preferences → Webserver** and turn on **Enable Webserver & REST API**. Note the port (usually `8080`).
2. In Relay, open `Relay > Settings` → **Resolume** and add a profile with the Resolume computer's IP address and port. Use `127.0.0.1` when Resolume runs on the same Mac.
3. Add the **Resolume** module to a tile, or a **Resolume** node in Automation View.

## The Resolume module

Each row shows one layer and the clip playing on it:

- **Layer and clip name**, with a thumbnail of the clip.
- **Time left** for clips that play once (for example `-0:18`), so you know when a walk-in video or countdown ends.
- **Played / length** (for example `0:02 / 0:20`). Looping clips show **Looping** and the time played instead of time left. A paused clip shows **Paused**.
- **BPM** and a status dot in the header.

The time counters update live over Resolume's WebSocket. If Resolume stops answering, the tile dims and keeps showing what it last saw, with a "No new data" badge. After 30 seconds it shows "Can't reach Resolume" with a **Retry** button.

### Settings

- **Profile** — which Resolume profile to read.
- **Layer** — **All layers** shows every layer that is playing, top layer first. Pick one layer to always show it, even when nothing is playing on it. Use the reload button if you've added layers in Resolume.
- **Show title**, **Show thumbnails**, and **Thumbnail size**.
- **Refresh** (1–10 s) — how often clip names and lengths are re-read. Time counters update live in between.

## The Resolume node

The Resolume node is a destination in Automation View. Link a trigger to it, for example a ProPresenter slide change, to fire one clip or column each time the trigger fires.

- **Profile** — which Resolume profile to send to (**First enabled** by default).
- **Fire** — **Clip** or **Column**, then pick it from the list read from Resolume. Use **Refresh clips and columns** after you change the composition.

The node saves both the position and the name. If the clip moves to another slot, the node still finds it by name. If the name is missing, or is in more than one place, the node doesn't fire and shows why on the node. One node fires one clip; add more nodes for more clips.
