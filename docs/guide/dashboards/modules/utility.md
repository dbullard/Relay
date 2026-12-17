# Utility Modules

A guide to the utility modules in Relay used for layout, formatting, and general info.

Relay provides several utility modules that help you structure your dashboard, display static information, and execute simple commands.

## Informational Modules

### Text
- **Setup:** Add the Text module and type your content. Use the inspector to adjust fonts, sizes, and colors.
- **Features:** Supports rich text formatting. Use it to label sections, provide operator cues, or display static lyrics.
- **Shared Values:** Text inputs can use values you define in the Variables window, so you can change a value once and have it update everywhere it is used. See [Shared values and variables](../variables.md).

### Image
- **Setup:** Add the Image module and upload a file from your Mac.
- **Features:** Supports standard image formats. Useful for branding your dashboard with a church logo or displaying reference stage plots.

### Document
- **Setup:** Add the Document module and select a PDF or Word document.
- **Features:** Provides a scrollable, preview-only view. Perfect for keeping rundowns or schedules visible without leaving the app.

### Webpage
- **Setup:** Add the Webpage module and enter a valid URL.
- **Features:** Embeds a live web view. Useful for displaying external resources, secondary dashboards, or web-based tools.

---

## Structural and Action Modules

### Separator
- **Setup:** Add the Separator module to a tile containing multiple other modules.
- **Features:** Adds a visual break (horizontal or vertical line) to help you group related controls visually.

### Button
- **Setup:** Add a Button module, then add one or more buttons to it — a single Button module now holds a group of buttons sharing a common layout and style, not just one. Customize each button's label, icon, and color individually, and choose a grid layout for the group.
- **Icon picker:** A searchable popover across roughly 340 SF Symbols, replacing the older preset grid and free-text entry — type to filter instead of scrolling or typing an exact symbol name.
- **Features:**
  - **Press type:** Momentary (runs once per press) or Toggle (also flips the button on and off). A press counts when you let go; slide off the button first to cancel it.
  - **Ask before running:** Asks you to confirm before the button does anything, including its linked automations. Write your own question and message, or leave them blank to have it name the button — useful for anything destructive or hard to undo live.
  - **Cooldown:** Set a minimum interval between presses to prevent accidental double-fires.
  - **Works in:** Live Mode only, Edit mode only, or always.
  - **Advanced:** The delay between commands, whether presses are ignored while the button is running, and what the button shows as it's pressed, runs and finishes.
  - Buttons can trigger in-app actions directly (like clearing transcriptions or SPL logs) or be bound to Manual Triggers in Automation View to kick off larger automated workflows.

### Picker
- **Setup:** Add a Picker module and link it to a Roster or a static list of options.
- **Features:** Lets operators dynamically assign people or equipment to specific roles directly from Live Mode.

---

## Time and Clocks

### Time
- **Setup:** Add the Time module and choose your preferred time format (12h/24h) and styling.
- **Features:** Displays the current system time in a highly visible format to keep your team on schedule. A new clock grows to fill its tile; turn off **Fill the tile** under Clock to set its size with the tile's font size instead.

### Timecode
- **Setup:** Add the Timecode module, then pick a **Source** in the inspector:
  - **MIDI:** MIDI timecode (MTC) from any MIDI input, or **Automatic (all sources)**. A DAW on the same Mac, a network MIDI session, or a USB MIDI interface all work.
  - **Audio (LTC):** Linear timecode on an audio input and channel. On iPad, the input is one of the iPad's audio inputs (a USB audio interface, for example). iPadOS uses one input at a time for the whole app, so an LTC tile and a dB Reader or Live Transcription tile on a different input take turns.
  - **Relay link:** Timecode another linked Relay computer is sharing. The list appears once a linked computer shares timecode (see [Share timecode with linked computers](../../protocols/lan-sharing.md#share-timecode-with-linked-computers)).
- **Features:** Monitors and displays incoming timecode data, ensuring operators stay synchronized with your DAW or lighting timeline.
- **Frame rate:** Relay detects the frame rate on its own and shows it under the digits and in the inspector, for example **29.97 fps DF**. Drop-frame timecode uses a semicolon before the frames (`01:00:00;00`). Telling 23.976 from 24 fps, or 29.97 NDF from 30 fps, takes about three seconds of running timecode.
- **Send timecode out:** Relay can pass on timecode it receives as MIDI timecode, so lighting, video, or DAW apps can chase it. See [Send MIDI timecode](../../protocols/midi.md#send-midi-timecode).
