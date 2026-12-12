# Wireless Modules

Modules for monitoring Shure and Sennheiser wireless microphone and IEM systems.

Monitor the health of your wireless audio systems, including RF strength, battery life, and audio levels.

> [!NOTE]
> The standalone **Shure** module is stable. **Shure Overview** (the multi-device summary) needs Preview, and **Sennheiser** carries a Preview badge in the module picker — see each section below.

## Shure

A detailed module for monitoring a single Shure wireless channel.

### Setup
1. Add the **Shure** module to a tile.
2. Select a specific discovered Shure receiver and channel.

### Features
- **Granular Data:** Displays detailed RF strength, exact battery percentage/runtime, and audio metering.
- **10-segment mic meter:** The audio meter uses 10 segments with a -60 dBFS floor for finer readings on quiet signals.
- **Transmitter Info:** Shows the linked transmitter type and frequency band.
- **Per-channel visibility toggles:** Independently show or hide device name, channel name, IP/port, frequency, battery, RF strength, and the audio meter — useful for a compact tile that only needs one or two pieces of data.
- **Demo mode:** Preview the module with fake data (a configurable mic/rack name, battery percentage, and frequency) before a real device is connected, so you can build a layout ahead of time.

---

## Shure Overview `Preview`

A centralized module for monitoring multiple Shure wireless devices at once. It needs Preview (**Settings → Preview Features**, then restart Relay).

### Setup
1. Ensure your Shure receivers are connected to the same network and discovered in **External Devices**.
2. Add the **Shure Overview** module to a large tile.
3. Choose all Shure devices or a specific selection, and pick the tab it opens on (Auto, Mics, or IEMs).

### Features
- **High-Level Summary:** Perfect for catching issues at a glance without building individual tiles for every mic.
- **Dynamic Polling:** Uses optimized `METER_RATE` tiers to efficiently surface warning states, low batteries, or offline channels while reducing network load.
- **Thresholds:** Separate low-battery and critical-battery percentages (default 30% / 15%), and low-RF and critical-RF thresholds (default level 2 / level 1), each driving the severity coloring on a channel.
- **Stale telemetry timeout:** A channel is flagged stale if it hasn't reported in 8 seconds by default.
- **Audio activity display:** Choose Off, Signal light, or Meter for how a channel's live audio activity is shown.
- **Sort order:** Severity, Device and channel, Name, Battery, or RF.
- **Display:** List or card layout, with small/medium/large card sizing, and a toggle to hide offline channels entirely.
- **Person assignment:** Link a channel directly to a person, so the overview can show who's wearing which mic.

### Alerts

Turn on **Alert me when a channel needs attention** in the tile's settings to get a notification when something goes wrong, even when Relay isn't in front. Each alert also shows as a message inside Relay. Choose which problems alert:

- **Battery low or critical**, using the battery thresholds above
- **RF critical, interference or encryption mismatch**
- **Receiver loses connection** (a receiver that was connected during this Live session drops off the network)
- **Battery won't last the service** (see [Battery check](#battery-check))

Each problem alerts once when it starts, and again only if it gets worse (low battery turning critical, for example). A problem has to clear for 30 seconds before it counts as over, so a reading that flickers doesn't keep alerting. Turn off **Play a sound** for silent alerts. The bell in the summary bar shows that alerts are on. The first time, macOS or iPadOS asks for permission to show notifications; without it you still get the in-app message and a sound.

### Battery check

Before a service, the summary bar shows whether every mic that's on will last until the service ends: **Lasts to 12:15 PM**, or **2 to check** when some won't. Click the chip for a list of every mic, showing when each battery runs out and how many more minutes it would need.

Choose where the end time comes from under **Battery check** in the tile's settings:

- **From Planning Center:** the end of the service under way, or the next one starting within 12 hours, in the Planning Center plan loaded on the same dashboard tab
- **At a set time:** a fixed time each day
- **Off**

**Spare time** (15 minutes by default) is how long past the end a battery should still have. The check uses the time left that transmitters with Shure rechargeable batteries report; a receiver that only reports a battery percentage shows the percentage and is marked as having no time estimate. Spare channels (off, with nobody assigned) are left out, and a channel with a person assigned but its transmitter off is flagged.

### Channel details

While the tile is live, click a channel's card to open its details:

- **Transmitter:** the linked model (for example, ULXD2 handheld or AD1 bodypack), battery, and whether its menu or power button is locked
- **RF:** signal strength per antenna in dBm, and which antennas are receiving, where the receiver reports it
- **Interference** and **Encryption:** whether the receiver detects interference on the channel's frequency, and whether it can decode the transmitter (an encryption mismatch means no audio)

Interference shows on the card as a warning, and an encryption mismatch as critical. Both can alert.

What you see depends on what each receiver reports. As a guide (QLX-D uses the same commands as ULX-D):

| | ULX-D | Axient Digital | SLX-D |
|---|---|---|---|
| Signal per antenna | Level and active antenna | dBm for each antenna | — |
| Interference | Yes | Yes | — |
| Encryption | Yes | Yes | — |
| Transmitter model | Yes | Yes | Yes |
| Locks | Menu and power | Menu and power | — |
| Gain | Yes | Yes | Yes |
| Mute | Yes | Yes | — |

### Receiver gain and mute

The channel details include the receiver's **Gain** (−18 to +42 dB, in 1 dB steps) and **Mute**, when the receiver reports them. To prevent accidental changes, the controls stay off until you turn on **Allow changes**, and muting asks you to confirm first. Changes go straight to the receiver, so try them on a spare channel before relying on them live.

Relay doesn't change frequencies: a new frequency also has to be set on the transmitter and checked against the rest of your frequency plan.

### History

Click the clock button in the summary bar to see what happened on the wireless over the last 12 hours:

- **Timeline:** battery and RF over time for every channel, recorded every 30 seconds while its transmitter is on. A gap in a line means the transmitter was off.
- **Events:** transmitters turning on and off, receivers dropping off the network and coming back, and every alert.

**Export CSV…** saves the readings and events as a spreadsheet. History is recorded only while Live mode is on, and is kept in memory: quitting Relay clears it, so export anything you want to keep.

### Frequency check

The Overview checks the frequencies your receivers report and shows **N frequency conflicts** in the summary bar when it finds any:

- **Too close:** two channels closer than the minimum spacing (350 kHz by default)
- **Intermod:** two transmitters whose third-order intermodulation product (2 × f1 − f2) lands within the margin (100 kHz by default) of another channel. These come in pairs: if A and B hit C, then A and C hit B.

Adjust both under **Frequency check** in the tile's settings. Lower the spacing if your receivers run in high-density mode. The check looks at the frequencies already set; it doesn't scan the room for open spectrum. Coordinate new frequencies in Shure Wireless Workbench or Sennheiser WSM.

### Sennheiser receivers `Preview`

Turn on **Include Sennheiser** to show your Sennheiser receivers' channels alongside the Shure ones, with the same cards, alerts, battery check, and history. Sennheiser receivers don't report whether a transmitter is on, so Relay treats a channel with a battery reading as on, and one with no battery and no signal as off. Channel details, gain, and mute are Shure-only.

This option hasn't been tested with real Sennheiser receivers yet; check the readings against the receiver before relying on them.

### Chargers `Preview`

Add Shure SBC220, SBC240, SBC840, or SBC840M networked chargers under **Chargers** in the tile's settings (a name and the charger's IP address). The summary bar then shows how many batteries are full or charging, or how many need checking. Click it for every bay: charge, time to full, battery health, and errors such as **Check battery** or **Too hot to charge**. Relay connects to chargers on port 2202 only while the tile is live.

Charger support hasn't been tested with a real charger yet.

---

## Sennheiser

Provides monitoring for Sennheiser wireless systems — see [Wireless Devices](../../integrations/wireless-devices.md#sennheiser-workflows) for the full supported model catalog and connection details.

### Setup
1. Add the **Sennheiser** module to a tile.
2. Choose a channel. With only one Sennheiser receiver set up, Relay picks its first channel for you.

How often the receiver is checked is set on the receiver, not on the tile. See [Sennheiser workflows](../../integrations/wireless-devices.md#sennheiser-workflows).

### Features
- **Status Monitoring:** Tracks battery life, RF, and AF levels for supported Sennheiser receivers.
- **Spectera:** Live state updates for Spectera systems, with pinned certificate trust and authenticated connection tests.
- **Preview badge:** The module is available in all builds, but is still marked Preview in the module picker.
