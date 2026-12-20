# Resolume: see what's playing and fire clips

Show what each Resolume layer is playing, with time left, and fire clips or columns from Automation View.

> [!WARNING]
> The Resolume module and node carry a Preview badge. They are available in every build and have been checked against Resolume Arena 7.29. Test them with your own composition before you rely on them in a live show.

## Setup

1. In Resolume, open **Preferences → Webserver** and turn on **Enable Webserver & REST API**. Note the port (usually `8080`).
2. In Relay, open `Relay > Settings` → **Resolume** and add a profile with the Resolume computer's IP address and port. Use `127.0.0.1` when Resolume runs on the same Mac.
3. Add the **Resolume** module to a tile, or a **Resolume** node in Automation View.

## The Resolume module

The module has two views. New tiles start on **All layers**. Tiles you made before this choice existed stay on **Now playing**.

### All layers

One row for every layer, top layer first, as in Resolume. Each row shows a picture of the clip, the clip and layer names, and what the layer is doing:

- **Time left** with a progress bar, for clips that play once. It turns orange shortly before the end, and says **Ended** when the clip stops on its last frame.
- **Loop** and its length, for clips that repeat.
- **On**, for stills and other clips without a length.
- **Paused**.
- **Bypassed**, **Group bypassed** or **Not soloed**, when the layer doesn't reach the output. These rows are dimmed.
- **Opacity**, next to the layer name, when it isn't 100%. It combines the opacity and master faders of the layer and its group.
- **Nothing playing**, for an empty layer.

The header shows the composition name, the open deck and the BPM. A line above the rows warns you when the whole composition is bypassed or its master is at 0%.

In a smaller tile, each layer takes one line without a picture. If the layers still don't fit, the list scrolls and shows how many more are below.

This view is for watching only. Nothing in it changes Resolume.

### Now playing

Only the layers with something playing, or one layer you pick:

- **Layer and clip name**, with a thumbnail of the clip.
- **Time left** for clips that play once (for example `-0:18`), so you know when a walk-in video or countdown ends.
- **Played / length** (for example `0:02 / 0:20`). Looping clips show **Looping** and the time played instead of time left. A paused clip shows **Paused**.
- **BPM** and a status dot in the header.

### If the connection drops

The time counters update live over Resolume's WebSocket. If Resolume stops answering, the tile dims and keeps showing what it last saw, with a status badge. After 30 seconds it shows "Can't reach Resolume" with a **Retry** button.

### Settings

- **Profile** — which Resolume profile to read.
- **View** — **Now playing** or **All layers**.
- **Show empty layers** (All layers view) — turn this off to list only the layers with something on them.
- **Warn before end** (All layers view) — how long before the end of a clip its time turns orange: **Off**, **10 seconds**, **30 seconds** or **1 minute**.
- **Layer** (Now playing view) — **All playing layers** shows every layer that is playing, top layer first. Pick one layer to always show it, even when nothing is playing on it. Use the reload button if you've added layers in Resolume.
- **Show title**, **Show thumbnails**, and **Thumbnail size**.
- **Refresh** (1–10 s) — how often clip names and lengths are re-read. Time counters update live in between.

## The Resolume node

The Resolume node is a destination in Automation View. Link a trigger to it, for example a ProPresenter slide change, to fire one clip or column each time the trigger fires.

- **Profile** — which Resolume profile to send to (**First enabled** by default).
- **Fire** — **Clip** or **Column**, then pick it from the list read from Resolume. Use **Refresh clips and columns** after you change the composition.

The node saves both the position and the name. If the clip moves to another slot, the node still finds it by name. If the name is missing, or is in more than one place, the node doesn't fire and shows why on the node. One node fires one clip; add more nodes for more clips.
