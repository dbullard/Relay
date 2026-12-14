# KLANG in-ear processors: mixes, meters, and engineer cue

Connect a KLANG processor (KLANG:vokal, :konductor, :fabrik, or DMI-KLANG) to see its mixes and meters in Relay, put a musician's mix on the engineer's cue output, and change mutes and levels from automations.

Relay talks to the processor the way KLANG:app does, over the network on UDP port 9110. The processor needs KOS 6.1 or later.

## Add a KLANG processor

1. Open `Relay > Settings`, then select **External Devices**.
2. Click **Scan Network…** to find processors on your network, or click **+** to add one by IP address and set the type to **KLANG Processor**.
3. Enter the processor's IP address if Relay didn't find it, and save.

Once connected, the device page shows the processor's unit name, KOS version, mixes, and the channels in each mix.

The scan only asks processors to identify themselves. It doesn't change anything on the processor, and processors stop listening to it on their own.

## Let Relay make changes

Relay only reads from a processor until you allow more. On the device page, turn on **Let Relay Control This Processor**, then choose which **Commands Relay May Send**:

- **Mutes:** Mute and unmute inputs in the mixes you allow.
- **Levels:** Set and nudge input levels, and nudge whole mixes, in the mixes you allow.
- **Engineer Cue:** Play any mix on the processor's cue output. Musicians' mixes don't change.
- **Snapshot Recall:** Recall snapshots. This changes every mix at once, and hasn't been tested on a processor yet.

For mutes and levels, also pick the **Mixes Relay May Change**. These settings apply to this computer only, so a second Relay computer can't change mixes unless you allow it there too.

**Changes Relay Sent** lists each command, and whether the processor confirmed it.

> [!WARNING]
> Changes to a musician's mix are heard in their ears straight away. Allow only the mixes and commands you need, and test them before a service.

## KLANG Cue module `Preview`

The **KLANG Cue** module gives the engineer one button per in-ear mix. Pressing a mix plays it on the processor's cue output, as KLANG:app's Engineer Cue does; **Cue Off** stops it. In the inspector you can choose which mixes show, how many buttons fit in a row, and whether pressing the cued mix again turns cue off. Buttons work in Live Mode, or while editing too if you turn that on.

It needs **Engineer Cue** allowed on the processor.

## Automation actions

Add a **KLANG** action in Automation View, pick the processor, and choose a command:

- **Mute Input** (mute, unmute, or toggle), **Set Input Level**, **Nudge Input Level**
- **Set Mix Level**, **Nudge Mix Level** (Relay keeps a mix at 0 dB or below)
- **Cue Mix**, **Cue Off**
- **Recall Snapshot**, **Next Snapshot**, **Previous Snapshot**

Each command needs its permission allowed on the processor, and mutes and levels need the mix allowed too. A command that isn't allowed shows as not sent.

## Meters and shared values

- The [Console Meters](../dashboards/modules/audio-visual.md#console-meters-preview) module can show one meter per KLANG mix.
- Shared values named `klang_<device name>_…` carry the connection state, unit name, KOS version, mix names and levels, input names, and mute counts. Use them in Text modules or automations.

## Troubleshooting

### Relay can't connect
Check the IP address, that this computer and the processor are on the same network, and that nothing else on this computer uses UDP port 9110. If Relay says the processor needs a newer KOS, update the processor to KOS 6.1 or later.

### A command shows as not sent
Check that **Let Relay Control This Processor** is on for this computer, that the command is allowed, and, for mutes and levels, that the mix is allowed.
