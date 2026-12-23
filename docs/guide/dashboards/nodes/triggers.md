# Trigger Nodes

Start automation workflows based on specific events or thresholds.

Trigger nodes are the starting points of your automation graphs. When a trigger condition is met, a signal is sent down the graph to execute actions. Most triggers include a **cooldown** setting (in seconds) that prevents the same trigger from firing again immediately after it just fired.

## OSC Receive

Fires when an OSC message arrives on Relay's OSC listener.

- **Setup:** Set the address pattern to match. Under `Relay > Settings` → **MIDI, OSC & Timecode** → **OSC**, the OSC listener must be turned on.
- **Features:** Drives automation directly from show control systems, consoles, or any app that can send OSC.

## MIDI Receive

Fires when a MIDI message arrives on a selected MIDI input.

- **Setup:** Choose the MIDI source and the message type to watch for. Under `Relay > Settings` → **MIDI, OSC & Timecode** → **MIDI**, MIDI Input must be turned on.
- **Features:** Works with Note On/Off, Program Change, Control Change, and SysEx messages, so you can trigger from a MIDI controller, DAW, or lighting console.

## Time

Fires on a schedule or at specific times.

- **Setup:** Choose a specific time of day or a recurring interval (e.g., every 5 minutes).
- **Features:** Useful for automated health checks, network pings, or daily reset routines.

## dB Threshold

Fires when a Measurement input crosses a set decibel level.

- **Setup:** Select a Measurement input from Global Audio Settings, set the threshold in dB, and choose whether it fires when the level goes **above** or **below** that value. Cooldown defaults to 2 seconds so a level hovering near the threshold doesn't spam the graph.
- **Features:** Useful for auto-muting channels, triggering visual alerts on the dashboard, or logging loud events.

## Wireless Status

Fires from Shure or Sennheiser wireless channel state — there's a separate trigger for each brand.

- **Setup:** Pick a device and a channel, or **Any Channel**, then choose what to watch for:
  - **Battery below** a percentage, or **RF below** a signal level.
  - **Audio clip:** the channel is clipping. Shure uses the receiver's own clip light. Sennheiser uses the level you set.
  - **Interference** or **Encryption mismatch** (Shure only, Preview).
  - **Disconnected:** a receiver that was connected stops answering. Relay waits to be sure, usually 5 to 35 seconds. A receiver Relay hasn't reached since Live Mode started doesn't count, and neither does leaving Live Mode.
  - **Reconnected:** the receiver is back after **Disconnected**.
- **Any Channel:** One node watches the whole receiver. It fires once for each channel when a problem starts, and again only after the problem has been gone for 30 seconds. Mics and packs that are off are ignored. Low RF has to last 12 seconds, so switching a mic off doesn't fire it.
- **One channel:** **Battery below**, **RF below** and **Audio clip** fire again after each cooldown while the problem lasts. Cooldown defaults to 60 seconds.
- **Payload:** What happened, such as `Pastor mic, 15%`. Link the trigger to a Variable to show or send it. Battery and RF also carry the number. If several channels go bad at once, the text names them all and the number is the first one's.
- **Connection:** In Live Mode, a trigger that's linked to another node keeps its receiver connected. You don't need a wireless tile on the dashboard. It shares the connection the tiles use.
- **Features:** Good for warning operators about a dying battery or a channel dropping out mid-service without watching the wireless tile constantly.

## Manual Trigger

Fires when an operator interacts with the dashboard.

- **Setup:** Add a Button module to a dashboard tile, then add a Manual Trigger node and link it to that button.
- **Features:** Lets operators manually launch complex automation sequences (like a "Pre-Service Setup" macro) with a single click. Also useful for firing a trigger on demand while you're testing a graph.

## Keystroke Trigger

Fires when a Relay keyboard shortcut is pressed.

- **Setup:** Add the node and assign a keystroke in the inspector.
- **Features:** Lets an operator fire an automation from the keyboard without touching a tile at all — handy when hands are already on a console or keyboard shortcut workflow.

## Word Trigger

Fires when a specific word or phrase is detected in a live transcript.

- **Setup:** Requires an active Live Transcription module. Add the node, link it to the transcription module, and enter one or more trigger words or phrases as separate rules.
- **Features:** Enables voice-activated workflows, like advancing a slide or firing a cue when a speaker says a specific phrase. Each rule has its own output port, so a matched phrase can route to its own downstream action instead of every match sharing a single output.

## Planning Center

Fires on a Planning Center event for the tab's plan.

- **Setup:** Choose the event:
  - **LIVE item changed:** Planning Center LIVE moved to another item. The new item's title is the payload.
  - **LIVE item ran over:** the LIVE item reached the end of its planned length. Fires once per item.
  - **Plan updated:** the plan was loaded or refreshed in Relay. Triggers made before LIVE events keep this event.
  
  An optional item filter limits the trigger to one item (like "Sermon"). Cooldown defaults to 2 seconds.
- **Features:** Fire a lighting cue or a notification when the sermon goes live in Planning Center, or warn the stage when an item runs long. Relay checks LIVE every few seconds, so a LIVE event can arrive up to about 5 seconds after the change. A move made with a LIVE tile's Next or Back button arrives in about a second. It isn't for cues that need frame accuracy.

## Value `Preview`

Fires when one of Relay's [live values](../variables.md) changes, matches something, or crosses a number. It carries a Preview badge because it is new, but it doesn't need the Preview switch.

- **Setup:** Pick the value with the `#` button, or type its name. The node shows what it is now. Then choose when to fire:
  - **Changes:** any new value.
  - **Is** or **Is not:** text, a number, or true/false. Capital letters don't matter.
  - **Goes above** or **Goes below:** a number. It fires once when the value crosses, and again only after it has gone back.
- **Stays that way for:** how many seconds it has to last first, so a brief blip doesn't fire. For **Changes** this is **Settles for**: the value has to stop changing for that long.
- **Cooldown:** defaults to 5 seconds, so an automation that changes the value it watches can't set itself off in a loop. If the value changes during the cooldown and stays that way, the trigger fires when the cooldown ends.
- **Payload:** the value itself, as text and, when it is one, as a number or true/false.
- **When it doesn't fire:** for what the value already was when Live Mode started, or for a value Relay isn't getting right now.
- **Examples:** Planning Center LIVE's `remaining_seconds` goes below `120`: message the stage. A processor's `online` value is `false` for 5 seconds: alert the booth.
- **Limits:** Relay checks about once a second, and some values refresh every 2 seconds. Don't use it for cues that need exact timing. With linked computers, the value has to be available on the computer that runs the automations.

## Timecode `Preview`

Fires when incoming MIDI timecode (MTC) reaches a set time, starts, or stops. It carries a Preview badge because it is new, but it doesn't need the Preview switch.

- **Setup:** Choose the event: **Reaches a timecode**, **Timecode starts**, or **Timecode stops**. For **Reaches a timecode**, enter the time as `HH:MM:SS:FF` (use `;` before the frames for drop-frame). Choose the MIDI source, or **Automatic** to listen to every MIDI input, as a Timecode tile does.
- **Features:** Fire lighting, slide or console cues from a DAW or show-control timeline. It works on the incoming timecode itself, so use it for cues rather than the `timecode_midi` [shared values](../variables.md), which refresh only every half second or so.

## DAW Transport `Preview`

Fires when a DAW Transport tile's DAW starts or stops playing or recording. It carries a Preview badge because it is new, but it doesn't need the Preview switch.

- **Setup:** Choose the event: **Starts playing**, **Stops**, **Starts recording**, or **Stops recording**, and the DAW Transport tile to follow, or any DAW Transport tile.
- **Features:** Turn on a "Recording" light or notify the booth when Pro Tools starts recording. Relay reads the DAW's HUI or MCU transport lights, so the tile must use HUI or MCU and receive the DAW's feedback. See [DAW Transport](../modules/audio-visual.md#daw-transport).

## Music Player

Fires when a music player changes track, starts, pauses, or closes.

- **Setup:** Choose the player (Spotify or Apple Music on this Mac, or the Spotify account) and the event: **Track Changed**, **Playback Started**, **Playback Paused or Stopped**, or **Player Closed or Offline**.
- **Features:** Dim the house lights when walk-in music starts, or show the song title on a display. See [Music](../../integrations/music.md).

## App State Trigger

Fires on application-level events.

- **Setup:** Choose the event: **App Launch**, **Enter Live Mode**, **Exit Live Mode**, or **Tab Switch**.
- **Features:** Useful for resetting variables when entering Live Mode, sending initialization commands to consoles when Relay starts, or running a different setup automation per tab.

## ProPresenter State `Preview`

Fires when the current slide, presentation, message, or timer changes in ProPresenter.

- **Setup:** Turn on Preview features (`Relay > Settings` → **Preview Features**, then restart Relay) and connect ProPresenter under [ProPresenter](../../integrations/propresenter.md).
