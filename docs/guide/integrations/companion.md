# Companion: press buttons and set variables

Press Bitfocus Companion buttons, and set its custom variables, from Relay's automations and Button tiles. Companion can then run anything you've set up on that button, such as a switcher, a camera or a recorder.

> [!WARNING]
> Companion support carries a Preview badge. Try it on a spare Companion page before you rely on it in a live show.

## Setup

1. In Companion, open **Settings → Protocols** and turn on **HTTP API**. Leave **Deprecated HTTP API** and **REST API** as they are; Relay does not use them.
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

## When Companion doesn't answer

Relay sends commands to each Companion one at a time, in order. It doesn't try again: if Companion takes longer than 2 seconds, Relay reports that there was no answer, and the press may or may not have gone through.

A command that waited 2 seconds behind an earlier one is dropped, so old presses don't all fire when Companion comes back. The one exception is the Release of a button that Relay is holding, which is still sent.

## Dashboards shared with an older Relay

Relay 2.3.1 and earlier don't know about Companion. Update every computer that edits the dashboard before you add Companion to it:

- **Button tiles:** Relay 2.2.0 to 2.3.1 show a placeholder and keep the tile unchanged when they save. Versions before 2.2.0 can replace the tile.
- **Automations:** If an older Relay saves the dashboard, its Companion actions lose their settings. They then send nothing until you set them up again.

## The other direction

To start a Relay automation from a Companion button, send OSC to Relay. See [OSC](../protocols/osc.md#fire-relay-from-bitfocus-companion-a-stream-deck-or-qlab).
