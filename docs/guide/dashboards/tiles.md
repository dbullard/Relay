# Tiles: arrange and style your Relay dashboard layout

Learn how to add, move, resize, group, and visually organize tiles on the canvas.

Tiles are the layout containers on the Relay canvas. A clear tile layout is one of the biggest factors in whether a dashboard feels easy or stressful to use live.

## Common tile tasks

1. Add a tile from the toolbar.
2. Click to select it.
3. Drag it into place.
4. Resize it using the resize controls or handles.
5. Use the inspector to change appearance and layout behavior.

A new tile goes in the middle of the part of the canvas you can see: below the toolbar, above the zoom controls and clear of the inspector. If that spot is taken, it goes to the nearest free spot instead, with a small gap around its neighbours. If you double-click or right-click the canvas, the new tile goes where you clicked. If the tile grows when you pick its module, it moves again so it still doesn't touch the tiles around it.

## Resizing

Each tile has 8 resize handles — 4 edges and 4 corners — so you can resize horizontally, vertically, or diagonally from whichever side is easiest to grab. A live width × height readout appears next to the tile while you drag, so you can hit an exact size without guessing. Select more than one tile and only the shared edge handles remain active, so you can resize the whole group together without distorting individual tiles.

Tiles can be sized down to 44×44pt (previously 160×120pt), so compact button layouts and dense control grids fit much more tightly.

## Collapse a tile in Live Mode

Fold a tile down to a bar with its name, so things you need only a few times, such as quick commands or music, stay close without filling the dashboard.

1. Select the tile.
2. In the inspector, under **Tile Name**, turn on **Collapse in Live Mode**.
3. Choose **Opens**: **Down** keeps the bar at the top of the tile, **Up** keeps it at the bottom.

In Live Mode, press the bar to open the tile and press it again to fold it. On a Mac, **Escape** folds the last tile you opened. Tiles start folded each time you enter Live Mode, and each computer or iPad opens its own.

An open tile fills the place and size you gave it and sits on top of any tiles there. You can put other tiles in the space a folded tile leaves, even with **Allow tiles to overlap** turned off in Settings.

Everything inside a folded tile keeps running, including meters, video and alerts. Next to the name, the bar shows:

- **Buttons**: how many are on, such as "2 on". This counts buttons that show a toggle or SPL logging.
- **Music Player**: the song that is playing, "Paused" or "Fading out".
- **A command that failed**: the bar turns red and names it. Open the tile to dismiss the error or run the command again.

In Edit mode, collapsing tiles are folded too. Press the arrow on the bar to open one before you resize it. The rest of the bar selects and moves the tile.

The bar takes a little height from the tile, so a very short tile may need to be taller. If you share a tab with another computer, update Relay on both: an older version turns collapsing off when it edits the tab.

## Option-drag snapping

Hold **Option** while dragging a tile to snap it into a region of the canvas. A live preview shows where the tile will land before you release.

## Selecting multiple tiles

Selecting more than one tile brings up a floating toolbar with quick layout actions:

- **Region presets** — snap a single tile to a half, third, or quarter of the canvas with one click, similar to macOS window tiling.
- **Fill** — resize the selected tiles into an even grid that fills the space they already cover, with a 20-point gap between tiles. Tiles you didn't select aren't covered. The Fill buttons draw the grid you'll get: two to four tiles make one row or column, and more make rows, with a short last row stretched to full width.

**Edit ▸ Arrange** also has **Distribute Horizontally** and **Distribute Vertically**, which space the selected tiles evenly and keep their sizes. The first and last tiles stay put, and tiles closer than 20 points are pushed apart. To fill half, a third or a quarter of the canvas with several tiles, hold **Option** and drag one of them into that region.

## Tile Overview

The Tile Overview sidebar lists every tile on the current tab in one place — useful once a tab has more tiles than fit comfortably on screen at once. It supports:

- Searching tiles by name
- Toggling a tile's visibility on or off without deleting it
- Renaming a tile inline
- Setting an exact width and height numerically instead of dragging
- Seeing tile and group counts for the tab at a glance
- **Needs Attention**: modules that can't work as they're set up, such as a meter or RTA with no audio input, a receiver, console or input that was deleted, a Picker or Roster Team with no roster, an NDI feed with no source, or a Planning Center tile while Relay is signed out. Click one to open its settings.

## Guides

Guides are draggable reference lines for lining up tiles precisely. Add one from the canvas toolbar, then:

- **On Mac**, hold **Option** and drag the guide to reposition it.

Right-click (or long-press) a guide for **Edit Guide** — a popover where you can set its exact position numerically in pixels and pick a custom color — or **Delete Guide**. Guides stay a consistent visual weight regardless of canvas zoom level, so they're just as easy to grab zoomed all the way out as zoomed in.

## Helpful layout habits

- Put the most important live information in the largest tiles.
- Group related information together visually.
- Leave enough spacing for readability at a distance.
- Split crowded layouts across multiple tabs instead of overloading one screen.

## Helpful canvas tools

- Grid snapping
- Guides
- Duplicate tile
- Grouping
- Resize dashboard canvas
- Bring all tiles back into view if they drift off-screen

## Troubleshooting

### A tile seems missing

Use the command that brings all tiles back into the visible canvas.

### Tiles are difficult to align

Turn on grid snapping or guides and build from one strong anchor tile first.
