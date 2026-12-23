# Automation View: triggers, actions, and destinations

Build Relay automations using triggers, actions, utility nodes, and device destinations.

Automation View is Relay's node-based workspace for making things happen automatically.

> [!TIP]
> The easiest way to trust automation live is to earn that trust in layers. Build one reliable trigger and one reliable action first.

## Open Automation View

Use `View > Automation View` or `Command-2`.

## What it connects

- **Triggers** that start a workflow — see [Trigger Nodes](nodes/triggers.md)
- **Sources** that feed data into the graph, like Current Time or an imported console or wireless channel name — see [Source Nodes](nodes/sources.md)
- **Actions and destinations** that do something — see [Action & Destination Nodes](nodes/actions.md)
- **Utilities** like delays, repeaters, variables, branching, toggles, counters, sequences, latches, and merges — see [Utility Nodes](nodes/utilities.md)

## One board for the whole dashboard

A dashboard has one automation board, shared by all its tabs. It runs whichever tab is showing.

- **Triggers that don't come from a tile** fire once, from any tab. These are OSC, MIDI, keyboard shortcuts, Canvas Buttons and Time.
- **Triggers that come from a tile** belong to that tile's tab. MAIN's Word Trigger hears only MAIN's Live Transcription tile, and a tab's dB Threshold hears only that tab's meters.
- **Tab badges:** when more than one tab has tile nodes, each of those nodes shows its tab's name.
- **Tiles on other tabs keep working:** Live Transcription follows its own "Listen outside Live mode" setting. In Live mode, dB Reader meters and ProPresenter keeps polling on every tab. Hidden tiles don't run.
- **Older dashboards** are combined when they open. Each tab's own automation moves onto the board. A variable whose name is already taken gets the tab's name added, for example "Song (Christmas Week 1)", and that tab's text follows the new name.

## Outside Live mode

Automations keep running while you edit. Variables, counters, toggles, conditions and notices update as usual. Actions that send to another device don't send, and the node shows **Not Sent — Live Mode is off**. Those actions include consoles, OSC, MIDI, HTTP, ProPresenter, wireless and lights. The **Live** button shows whether things go out; no other badge appears.

These still send outside Live mode, because you press them on purpose:

- a trigger's **Fire** button
- Button tiles
- Enter and Exit Live Mode triggers

Leaving Live Mode also stops any automation that's waiting in a **Delay** or between a **Repeater**'s repeats, even one you fired yourself. What comes after the wait doesn't run, and going live again doesn't bring it back. Automations started by an **Exit Live Mode** trigger still finish.

To send all the time, set **Settings → General → Live Mode → When Not Live** to **Send Anyway**. Leaving Live Mode then stops nothing. While you edit, a **Sending While Editing** badge next to Live reminds you.

dB Reader and ProPresenter tiles only read their sources in Live mode, on every tab, so triggers that depend on them wait for Live mode too.

## Hold Automations

If an automation is doing the wrong thing during a service, press `Cmd-Ctrl-H`, or press the pause button beside **Live** and choose **Hold Automations**. In Live Mode it's also in the live menu.

- Automations stop sending to your gear, and any that are waiting in a **Delay** or **Repeater** stop for good, even ones you fired yourself.
- Live Mode, tiles and wireless monitoring carry on. Variables, counters and on-screen notices still update.
- **Fire** buttons and Button tiles still send, so you can run things by hand.
- Enter and Exit Live Mode automations are held too.

An orange **Automations Held** bar stays on screen until you press **Resume**. Nodes that would have sent show **Not Sent — Automations are held**. Nothing that was held is sent afterwards. Hold is never saved: Relay always starts with it off.

You can also put it on a Button tile or an **App Control** node: **Hold automations**, **Resume automations** or **Toggle Hold Automations**. These App Control commands work while automations are held, so a Stream Deck that sends OSC or MIDI to Relay can both hold and resume.

**With linked computers**, holding on any of them holds the computer that sends this dashboard's automations. If that computer can't be reached or runs an older Relay, a message says it isn't held and offers **Hold Here Instead**, which moves the automations to this computer and holds them.

**Dashboards shared with Relay 2.3.3 or earlier** still open there, but an **App Control** node set to a Hold command only shows "No selected devices to refresh". If that Relay saves the dashboard, set the node's command again.

## Sandbox Mode

Sandbox Mode lets you rehearse automations without touching your gear. They run as usual, and Relay lists what each one would have sent instead of sending it.

Press the pause button beside **Live** and choose **Turn On Sandbox Mode**. The button turns purple while it's on. You can also use `View > Sandbox Mode`, or search for "Sandbox" in the command palette. On iPad it's in the commands menu. A purple **Sandbox: Nothing Is Sent** bar stays on screen the whole time, with **Show Log** and **Turn Off** buttons.

- Everything an automation would send to other gear is logged instead: consoles, wireless, ProPresenter, Resolume, lights, OSC, MIDI, web requests and the rest. **Fire** buttons, **Run** buttons on nodes, and Button tiles are logged too.
- Automations run whether or not Live Mode is on.
- **Set Variable** and **Notify** stay on this computer, so they really happen.
- The log shows the trigger, then what each step would have sent, with names and variables filled in. **Copy** copies it as text.
- Smart Light nodes carry on down **Success**, because no light answers.
- If you enter Live Mode with it on, Relay asks whether to turn it off. Automations that run when you go live were only logged by then.

Turning it on or off stops automations that are waiting in a **Delay** or **Repeater**. When you turn it off, Toggles, Counters, Sequences and Latches go back to where they were, so your gear and the automation still agree. Variables keep their new values. Turn it off before you close the dashboard or quit, or those nodes stay where the rehearsal left them. Sandbox Mode is never saved: Relay always starts with it off.

**What it doesn't cover:**

- **Tiles you operate by hand**, other than Button tiles. ProPresenter, KLANG, music and DAW tiles still control your gear.
- **Other computers.** It applies only to the computer you turn it on. If another linked computer runs this dashboard's automations, that one still sends.
- **Relay's own connections.** Relay still connects to your gear to read it. If a console adds battery levels to channel names, those are still sent.
- **App Control nodes** are only logged, so a rehearsal won't switch tabs or leave Live Mode.
- **Triggers that only listen in Live Mode**, such as dB levels and ProPresenter, still need Live Mode.

## The same dashboard on two computers

When the same dashboard is open on two computers on one network, only one of them sends.

- The computer that was running first keeps sending. In Live Mode its toolbar shows **Sends from Here**.
- The other one doesn't send. Its toolbar names the computer that does, such as **FOH Sends**, and its nodes show **Not Sent — FOH sends instead**. Press **Run Automations Here** to take over.
- A held computer takes over by itself when the running one leaves the network.
- Just after a dashboard opens, Relay waits to send while it looks for linked computers (**Finding Linked Computers…**). This lasts up to 10 seconds. **Run Automations Here** skips the wait.

## Known limits

- **The same phrase can fire twice.** If two tabs each have a Live Transcription tile listening for the same phrase, each tab's Word Trigger fires.
- **Duplicates are only caught when they match exactly.** When tabs are combined, a chain of nodes is left out only if the board already has an exact copy: same nodes, same settings, same links. A copy you've since changed comes in as well, and both copies fire. Chains linked to tiles are always kept, because each tab's copy reacts to its own tile.
- **Renamed variables only update inside the dashboard.** When a combined tab's variable is renamed, that tab's text and node settings follow the new name. Anything outside the dashboard that used the old name doesn't: other dashboards, and other apps or devices that send to it.
- **Tabs joined from an older Relay keep their own automation.** A tab synced from a computer running an older Relay arrives with its own automation, and the board leaves it alone. Its timers, words and shortcuts don't run here. Fire and Button presses on that tab still do.
- **Shared tabs don't carry automation.** Each computer runs its own dashboard's board. A tab shared with another computer brings its tiles, not its automations.
- **Standalone Word Trigger nodes use one tab's rules.** Word Trigger nodes added on the board itself share the rules of the first tab that has a Live Transcription tile. Without such a tile they don't fire, and the node says which tab needs one.
- **Time triggers check once a second.** An interval shorter than a second still fires at most once a second. An "at time" trigger fires during its minute. If the Mac is asleep for that whole minute, that day's trigger is skipped.
- **Values an automation changes are saved within 5 seconds.** While an automation keeps changing values, Relay saves at most every 5 seconds, so a crash can lose the last few seconds of counter or variable changes.
- **On iPad,** tiles on other tabs stop when Relay goes to the background.
- **Two-computer hand-off is less tested.** Holding has been checked with two copies of Relay on one Mac. Taking over between two real computers hasn't been tested yet.

## Variables in automations

Values you define in the Variables window are available to automations as well as text inputs, so one change stays consistent across your graphs and dashboard. See [Shared values and variables](variables.md).

## Console destinations

Consoles are a special destination node: link it to a configured audio console and it exposes that console's own action set (mute, fader, scene recall, and more — the exact list depends on the console brand and model). Relay checks that any node linked into a console destination is actually usable by that console model — an incompatible link (for example, a Planning Center source feeding a console that can't rename channels) shows as a red-ring warning on the console node rather than failing silently.

## Best practices

- Start with one trigger and one action
- Test one path at a time
- Validate cooldowns and repeatability before using a flow live
- Name nodes clearly once a graph grows beyond a few connections
- Use `If / Else` only after the trigger and happy path already work — it's still labeled Preview in the node catalog
- Use `Variable` nodes when you want text or inbound values reused across more than one action
- Watch for warning pills on Condition and Console nodes — they surface dispatch failures (an operator that doesn't apply to the value type, a linked device that was removed) directly on the node instead of failing silently

## Troubleshooting

### The automation does not fire

Check that the trigger type matches the signal you're sending, the source device or service is selected correctly, the expected input format is being received, and the nodes are actually connected.

### The trigger fires but the action does nothing

Check that the destination device is online, the action parameters are valid, and the integration behind the action is configured.

### The graph became too hard to follow

Break larger flows into smaller patterns. A few reliable automations are easier to trust than one giant graph full of conditionals and retries — Relay's graph handling has also improved for large, dense automation views in recent releases, but smaller graphs stay easier to reason about regardless.
