# Companion: press buttons, read values and watch devices

Press Bitfocus Companion buttons, and set its custom variables, from Relay's automations and Button tiles. Show its values on your dashboard, or use them in automations. See when a device it controls stops working. Companion can then run anything you've set up on that button, such as a switcher, a camera or a recorder.

> [!WARNING]
> Companion support carries a Preview badge. Try it on a spare Companion page before you rely on it in a live show.

## Setup

1. In Companion, open **Settings → Protocols** and turn on **HTTP API**. Leave **Deprecated HTTP API** and **REST API** as they are; Relay doesn't use them.
2. In Relay, open `Relay > Settings` → **Companion** and choose **Add Companion**.
3. Enter the address of the computer that runs Companion. Use `127.0.0.1` when it runs on the same Mac. The port is `8000` unless someone changed it.
4. Relay tests the connection by asking Companion for its devices, which presses nothing. Choose **Test** to check again.

Companion 4.3 and later list their devices. With an older one, Relay says that something answered but didn't list its devices. Buttons and variables still work.

> [!IMPORTANT]
> Companion's admin password doesn't protect its HTTP API. While it's on, anyone on your network can press buttons.

## Find a button's position

Companion names a button by **page/row/column**. Rows and columns start at 0, so `1/0/3` is page 1, the top row, and the fourth button along. Rows and columns can be negative if your grid has been extended that way.

If you move the button in Companion, change its position in Relay too.

## From an automation

Add a **Companion** action in Automation View and choose what it does:

- **Press** presses the button and lets go.
- **Hold** and **Release** press and let go separately. Every Hold needs a Release, or the button stays held.
- **Turn Left** and **Turn Right** turn a button that is set up as a rotary control.
- **Set Variable** changes a custom variable that already exists in Companion. Insert a Relay variable to send its current value.

The node shows whether Companion accepted it, or why not. "Pressed" means Companion took the press. It doesn't mean that the device behind the button did what you wanted.

## From a Button tile

In the Button's settings, choose **Add command → Companion**. The actions are the same. With several commands, the Button shows its result when Companion has answered.

## Use Companion's values in Relay

Relay can read values from the devices Companion controls, and from your custom and expression variables. Each one becomes a Relay variable.

1. In Companion, open **Variables**, find the value you want and copy it. It looks like `$(atem:pgm1_input)`, `$(custom:stage_msg)` for a custom variable or `$(expression:on_air)` for an expression variable.
2. In Relay, open `Relay > Settings` → **Companion** and choose **Edit…** on the connection.
3. Under **Values to read**, paste it and choose **Add Value**. Relay shows its current value, or says it wasn't found.
4. Choose **Save**.

Within a few seconds the value is in the [Variables window](../dashboards/variables.md) under **Integrations**, named after what Companion calls it. For example, `$(atem:pgm1_input)` becomes `#{companion_atem_pgm1_input}`. You can use it anywhere that takes a variable, such as a Text tile or an automation.

Some useful values from Companion's ATEM connection:

| Companion | What it is |
|---|---|
| `$(atem:pgm1_input)` | The input on program |
| `$(atem:stream_active)` | Whether it's streaming |
| `$(atem:record_remaining_hms)` | Recording time left |

`atem` is the name that connection has in your Companion, so yours may differ. The values offered depend on the device and the Companion module's version.

Relay also adds a variable ending in `_connected`, which is `true` while Companion answers and `false` when it doesn't. To act on that, or on any value here, use the [Value trigger](../dashboards/nodes/triggers.md#value-preview).

> [!WARNING]
> Values can be a few seconds old. Don't use them for tally or to fire cues.

Good to know:

- Relay reads up to 40 values from each Companion, about once a second. While Companion isn't answering, it tries again every 5 seconds.
- If Companion stops answering, each variable keeps its last value and is marked disconnected.
- If you rename the variable or its connection in Companion, remove the old one in Relay and add the new one.
- If two Companions have a value with the same name, Relay adds `_2` to the second. The connection's settings show which name belongs to which.

## See when a device stops working

With Companion 4.3 or later, Relay checks every 5 seconds how the devices Companion controls are doing. If one stops working, the pill in the dashboard's toolbar shows it, for example **1 offline**. Click the pill for the list, with Companion's own reason. The same list is in the Tile Overview, under **Live**.

| Companion says | Relay shows |
|---|---|
| OK | Nothing |
| Connecting or Initializing | Nothing at first, then offline after 30 seconds |
| Warning | Nothing, because the device is still connected. Its message is in the connection's settings. |
| Anything else, such as Disconnected, Connection Failure, Bad Configuration or Authentication Failure | Offline, straight away |

If Companion itself stops answering, Relay shows that as one problem, not one for each device. This works with every version of Companion.

To choose which devices you hear about, open `Relay > Settings` → **Companion**, choose **Edit…** on the connection and look under **Devices**. You may want to turn off:

- devices that are often switched off on purpose
- devices Relay is also connected to itself, such as Shure receivers, which would otherwise be listed twice

Devices turned off in Companion are never shown as a problem. If you only run Companion some of the time, turn off its connection in Relay while it's closed.

## When Companion doesn't answer

Relay sends commands to each Companion one at a time, in order. It doesn't try again: if Companion takes longer than 2 seconds, Relay reports that there was no answer, and the press may or may not have gone through.

A command that waited 2 seconds behind an earlier one is dropped, so old presses don't all fire when Companion comes back. The one exception is the Release of a button that Relay is holding, which is still sent.

## Dashboards shared with an older Relay

Relay 2.3.1 and earlier don't know about Companion. Update every computer that edits the dashboard before you add Companion to it:

- **Button tiles:** Relay 2.2.0 to 2.3.1 show a placeholder and keep the tile unchanged when they save. Versions before 2.2.0 can replace the tile.
- **Automations:** If an older Relay saves the dashboard, its Companion actions lose their settings. They then send nothing until you set them up again.

## The other direction

To start a Relay automation from a Companion button, send OSC to Relay. See [OSC](../protocols/osc.md#fire-relay-from-bitfocus-companion-a-stream-deck-or-qlab).
