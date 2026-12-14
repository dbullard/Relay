# Connecting audio consoles to Relay for scene control

Connect supported mixing consoles to Relay to sync channel names, recall scenes, and send assignments.

Relay can connect to supported digital mixing consoles over your network, turning your dashboard into a control and monitoring surface for audio workflows.

## What audio console integration provides

- Channel-name sync
- Scene and snapshot recall on supported models — DiGiCo is the one notable exception; see below
- Planning Center assignments to console channels
- Rundown cues and snapshots
- MIDI-based scene mapping on supported models
- Automation destinations

> [!NOTE]
> Exactly which of these a given console supports depends on the model — see [Console actions](../dashboards/nodes/actions.md#console) for the full per-brand breakdown of what each integration can actually do.

## Add an audio console

1. Open `Relay > Settings`, then select **External Devices**.
2. Click `Add Device`.
3. Set the device type to `Audio Console`.
4. Choose the model or family.
5. Enter the host, IP, and port.
6. Configure any model-specific options.
7. Save the device.

## Which models are available

- **Always available, no badge:** DiGiCo, Behringer X32, and Midas M32.
- **Available with a Preview badge:** Allen & Heath Qu.
- **Preview models:** Allen & Heath dLive, Avantis, and SQ, Behringer WING, Avid VENUE S6L, and the Yamaha families (DM7, RIVAGE PM, and CL/QL) appear after you turn on `Relay > Settings` → **Preview Features** and restart Relay.

## Common model notes

- X32/M32: OSC-based workflows, channel-name sync, cue or snippet sending, plus standard scene recall, mute, level, and pan automation actions with no third-party bridge required
- Allen and Heath Qu: MIDI over TCP/IP, with 11 distinct automation action kinds (scene recall, soft key, channel/group/send/FX levels and mutes) — see [Console actions](../dashboards/nodes/actions.md#console)
- Allen and Heath SQ, dLive, and Avantis: MixRack or Surface target selection
- Yamaha: MIDI input and output plus Program Change mappings, across DM7, RIVAGE PM, and CL/QL model families; DM7 and RIVAGE also support standard scene recall, mute, level, and pan automation actions directly, with no third-party bridge required
- DiGiCo: show RTF import for channel mapping when needed, plus direct OSC channel-name sync, DiGiCo automation actions, and a clearer Brand/Model split in console settings

## DiGiCo

DiGiCo workflows include:

- syncing channel names from the console directly into Relay over OSC ("Sync from DiGiCo")
- Mute, Solo, Fader, and Recall Macro automation actions across input, aux, group, matrix, and control-group channel types
- picking channels by name across all of those channel types

> [!WARNING]
> DiGiCo consoles don't support true scene recall over this integration — snapshot actions can only create or rename a snapshot, not fire one. If your workflow depends on recalling a stored scene, plan around that limitation rather than around the "Scene and snapshot recall" feature listed above. One workaround: make a console macro that fires the next snapshot, and run it with a **Recall Macro** action.

### Share a DiGiCo console with a DiGiCo iPad

A DiGiCo console lets only one DiGiCo Pad device connect at a time, and Relay uses that connection. Relay on a Mac or an iPad can pass the connection on to the DiGiCo iPad app, so Relay and the DiGiCo iPad both work at once.

1. On the console, point the DiGiCo Pad entry at the IP address of the Mac or iPad running Relay, and note its send and receive ports.
2. In `Relay > Settings` → **External Devices**, select the DiGiCo console. Make sure its **Send Port** and **Receive Port** match that DiGiCo Pad entry.
3. Turn on **Share this console with a DiGiCo iPad**, and enter the **iPad IP address**. The ports the iPad app uses default to `9001` (the app sends) and `8001` (the app listens); change them if those are taken.
4. Leave **Announce this Mac (or iPad) to the DiGiCo iPad as the console** on, so the DiGiCo app finds Relay as a console.
5. In the DiGiCo app on the DiGiCo iPad, connect to the computer running Relay instead of the console, using the IP address and ports Relay shows.

Relay shows how much traffic it has passed each way. If it ignores packets from another address, check the iPad IP address.

> [!WARNING]
> While sharing is on, the DiGiCo iPad reaches the console through Relay. If Relay quits or the Mac sleeps, the DiGiCo iPad loses the console. On an iPad running Relay, keep Relay in front and run the DiGiCo app on a different iPad: Relay keeps the screen on while sharing, but iPadOS pauses Relay when another app is in front or the iPad locks. To fall back, point the iPad app at the console directly. Using these same ports on a spare DiGiCo Pad entry on the console means only the IP address in the iPad app has to change.

## Troubleshooting

If the console does not respond, verify the model, IP, port, network path, and any MIDI-specific prerequisites for that console family.
