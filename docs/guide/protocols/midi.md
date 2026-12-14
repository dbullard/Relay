# MIDI: trigger and control Relay workflows

Configure MIDI receive and send workflows in Relay on Mac.

Relay can receive and send MIDI on Mac.

## Enable MIDI receive

1. Open `Relay > Settings`.
2. Select **MIDI, OSC & Timecode**, under Connections.
3. Switch to `MIDI`.
4. Turn on `MIDI Input`.
5. Choose all sources or a specific input.
6. Refresh the device list if a device was just connected.

## Use MIDI in Relay

- MIDI Receive triggers in Automation View — matches Note On/Off, Program Change, Control Change, or SysEx messages, depending on what you're triggering from.
- MIDI Send actions in Automation View — sends the same message kinds to a connected MIDI destination.
- MIDI-based scene recall workflows — Yamaha consoles in particular map incoming MIDI Program Change numbers to named console scenes, organized into scene banks, so a MIDI Send action can recall a specific named scene rather than just firing a raw Program Change number.
- Timecode display workflows — Relay includes a built-in MIDI timecode parser for the Timecode module and DAW Transport's timecode display mode.
- DAW Transport module workflows. On a Mac, the module adds Relay's own **Relay HUI In** and **Relay HUI Out** ports, for a DAW on the same Mac. On iPad, connect the DAW through a Network MIDI session instead. MIDI triggers, the Timecode module and MIDI pickers ignore Relay's own ports (these two and the **Relay Timecode** output), so Relay never hears its own output.

MIDI Receive triggers pick up MIDI devices plugged in or removed while Relay is running, with no restart.

The **MIDI, OSC & Timecode** page also shows message counts and the last received MIDI event, which makes it much easier to verify routing before you build an automation.

## Send MIDI timecode

Relay can pass on timecode it receives as MIDI timecode (MTC), so lighting, video, and DAW apps can chase it without a network MIDI session.

1. Open `Relay > Settings` → **MIDI, OSC & Timecode**.
2. Under **Timecode Out**, set **Send MIDI timecode** to the timecode to pass on: an LTC audio input on this Mac or iPad, or a linked Relay computer that shares its timecode.
3. Set **MIDI output**. On a Mac, **Relay Timecode (virtual port)** is a MIDI input other apps on this Mac can pick; or choose a MIDI interface or network session to send to another device. On iPad, choose a MIDI interface or network session: iPadOS doesn't let Relay make its own MIDI port.

Relay doesn't send MIDI timecode it hears on its own MIDI inputs back out, so it can't loop timecode between devices.

## Troubleshooting

If MIDI triggers do not fire, confirm the correct input source is selected and that the sending device is emitting the message type you expect.
