# OSC: receive and send control messages in Relay

Configure OSC receive and send workflows in Relay for automation and control.

Relay can receive and send OSC messages over the network.

## Enable OSC receive

1. Open `Relay > Settings`.
2. Select **MIDI, OSC & Timecode**, under Connections.
3. Switch to `OSC`.
4. Turn on `OSC Listener`.
5. Set the listen port.
6. Point the sender at this Mac's IP and that same UDP port.

## Use OSC in Relay

- Use OSC Receive triggers in Automation View — set the address pattern you want to match (for example `/relay/trigger1`), and the trigger fires whenever a message arrives at that address.
- Use OSC Send actions to transmit a message to a target IP and port (defaults to port `9000`) at an address you define.
- Use OSC from Button modules when configured.

Beyond the main OSC listener, Relay can run additional custom listening ports at the same time — useful if you want to keep OSC traffic for different purposes (say, a console integration vs. a lighting console) isolated on separate ports rather than sharing one.

The **MIDI, OSC & Timecode** page also shows the current IP address, message counts, and the most recent OSC packet so you can validate traffic before wiring it into a graph.

## Fire Relay from Bitfocus Companion, a Stream Deck, or QLab

Anything that sends OSC can fire a Relay automation, including a Companion button or a Stream Deck run by Companion.

1. Turn on the OSC listener as above, and note this Mac's IP address and the listen port (default `8000`).
2. In Automation View, add an **OSC Receive** trigger with an address of your own, for example `/relay/walkin`, and wire it to the actions you want.
3. In the sender, send an OSC message to this Mac's IP, that port, and that address:
   - **Companion:** add a **Generic OSC** connection with this Mac's IP and port, then give a button a **Send message without arguments** action with the address.
   - **QLab:** add a **Network** cue whose destination is this Mac and port, with the address as the message.
4. Press the button or fire the cue, and check the message count on the **MIDI, OSC & Timecode** page goes up.

To send the other way, use the [Companion](../integrations/companion.md) action for Companion. For QLab, use an **OSC Send** action with its IP, port, and the address it listens for.

## Troubleshooting

If packets do not arrive, confirm the sender IP target, port, Local Network permission, and that no other app is already bound to the same port.
