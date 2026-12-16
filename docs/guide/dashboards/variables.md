# Shared values and variables: define once, use everywhere

Use the Variables window to define values once and reuse them across text inputs and automations.

The Variables window lets you define a value once and use it across text inputs and automations, instead of retyping it in each place. When the value changes, everywhere that uses it stays consistent.

## Open the Variables window

Choose `Window > Variables` or `View > Variables`. The window has two sections:

- **Suggested Variables:** values Relay offers automatically, grouped by source. Wireless telemetry from Shure devices appears here.
- **Custom Variables:** values you add yourself.

## Suggested wireless variables

Relay suggests a variable for each metric a wireless channel reports: **Audio**, **Battery %**, and **RF**. Each suggestion is named after the device and channel you saved, followed by the metric, and shows its device, channel, and metric underneath. For example, the battery level of a channel called `01-DRUMS` on device `IEM3.101` appears as `iem3_101_01_drums_battery`.

Each row also shows its status, such as **Never received** until Relay has heard from the device. Each row also has `+` and `−` controls.

Because suggestions use the names you saved for your devices, a battery or RF value is easy to recognize. See [Wireless devices](../integrations/wireless-devices.md) for how to add and name your devices.

## Online or offline

Relay adds a value such as `integration_iem_rack_online` for each device it is watching: Shure and Sennheiser receivers, KLANG processors, and Resolume. It is `true` while the device answers and `false` when it stops.

- The value appears once Relay has watched the device, so go into Live Mode with it connected first.
- While Relay isn't watching a device, its value is marked out of date instead of `false`. That includes receivers outside Live Mode, and Resolume while no Resolume tile is on screen.
- Using a receiver's online value in a tile or automation keeps Relay connected to that receiver in Live Mode.
- `integration_<device>_enabled` is different: it only says the device is switched on in Settings.

To act on one, use the [Value trigger](nodes/triggers.md#value-preview).

## Add a custom variable

1. Open the Variables window.
2. Select the `+` button in the window toolbar (**Add Manual Variable**).
3. Enter a **Variable name**. The **Source** is set to **Manual**.
4. Choose `Add`.

Use the search button to find a variable in a long list.

## Where you can use them

- **Text inputs**, such as the [Text module](modules/utility.md#text).
- **Automations**, alongside the [variable utility nodes](nodes/utilities.md) in Automation View.

## Related

- [Automation](automation.md) — Use variables inside graphs.
- [Live Mode](live-mode.md) — Wireless telemetry variables are suggested for live production.
