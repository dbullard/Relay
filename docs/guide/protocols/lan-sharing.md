# Share tabs with linked computers

Edit a tab together on several computers, view another computer's tab, or show a tab in any web browser.

Relay can share tabs with other Relay computers on the same local network in three ways:

| What you want | Changes go | Needs a linked computer |
| --- | --- | --- |
| Edit a tab together | Both ways | Yes |
| View a tab | One way | Yes, unless **View in a web browser** is on |
| Show a tab in a web browser | One way | No |

## Link two computers

Two computers must be linked before they can edit or view each other's tabs. There is no code to remember:

1. On both computers, open `Relay > Settings`, select **Linked Computers** and turn on **Work with other Relay computers**.
2. On one of them, choose **Link…** next to the other computer.
3. On the other computer, check the name in the question that appears, then choose **Approve** or **Deny**. If nobody answers within 30 seconds, the request ends.

After that the two computers know each other. To undo it, remove the computer under **Linked Computers**.

## Edit a tab together

1. On the computer that has the tab, right-click the tab and choose **Share This Tab for Editing**. You can also turn it on in Tab Settings.
2. On the other computer, open **Other Computers** in the tab bar and choose **Edit "…" Together**.

What anyone changes shows on every computer. Everything stays on your local network, but anyone on it can see the names of shared tabs, even without linking, so use a private network. Photos, documents and the people in Roster Team Assignments tiles are copied to each computer.

Connections to gear, such as ProPresenter, Resolume, wireless receivers, NDI, MIDI and audio inputs, stay each computer's own. When a tile says **Set up on this computer**, choose this computer's gear in the tile's settings.

When you press a button, the computer the tab belongs to runs the automation linked to it. If that computer can't be reached, the button says so. Commands set inside the button itself run on the computer where you press it.

The label on the tab tells you how it stands:

| Label | Meaning |
| --- | --- |
| From FOH | The tab belongs to the computer called FOH |
| Not connected | The computer it belongs to can't be reached. The tab stays, but doesn't update |
| Not updating | Nothing has come in for a while |
| View only | This computer only looks at the tab |

### Only look at a shared tab

Right-click the tab and choose **View Only on This Computer**, or choose **View** in Tab Settings. The tab keeps updating. You can still scroll its lists and zoom the canvas, but you can't move or change tiles or press buttons. The choice is for this computer only and changes nothing for the others.

Automations, Companion and MIDI can still work on a tab you only view.

### Stop sharing, or leave

- On the computer the tab belongs to, right-click it and choose **Stop Sharing This Tab…**. The other computers keep a copy that no longer updates.
- On another computer, choose **Leave This Tab…**. You can keep a copy or remove the tab. Nothing changes on the computer it belongs to.

### When the connection is lost

The tab stays on screen and says **Not connected**. You can wait, keep a copy that no longer updates, or remove the tab. When the computer is back, the tab connects again by itself. To try right away, right-click the tab and choose **Reconnect to** that computer.

If the tab was changed on both computers while they were apart, Relay asks which version to keep.

### When two people change the tab at once

Relay keeps both changes. Only when both people change the same tile, or both change the tab's own settings such as its name, does one change replace the other. The computer whose change was replaced says so, for example **FOH's change replaced yours**, with **Undo**.

While a tile's settings are open, changes to that tile from another computer wait until you close them.

## View a tab

Open **Other Computers** in the tab bar and choose **View "…"**. You see the other computer's tab as it is there, and can't change it. A web page shows as the last picture of it on that computer, and a video as its latest frame. Choose **Stop Viewing** when you are done.

To get your own copy instead, choose **Copy to This Dashboard**.

## Show a tab in a web browser

1. Open `Relay > Settings` and select **Web Browser**.
2. Turn on **View in a web browser**.
3. Copy the link and open it on any device on the same network.

A browser only shows the tab and doesn't have to be linked. The network port is under **Linked Computers → Advanced** and is `38475` unless you change it.

## Share timecode with linked computers

One Relay computer can share the timecode it receives, so a Timecode tile on another linked computer can follow it without a network MIDI session.

1. On the computer that receives the timecode, open `Relay > Settings` → **Linked Computers**.
2. Under **Shared with linked computers**, set **Timecode** to **Automatic (all MIDI sources)**, one MIDI source, or (on a Mac) an LTC audio input and channel.
3. On the other computer, add a Timecode module and choose the sharing computer under **Relay link** in its **Source** picker.

The following computer can also send that timecode out as MIDI timecode. See [Send MIDI timecode](midi.md#send-midi-timecode).

## Troubleshooting

### A computer or the web link can't be reached

Check that both devices are on the same network, that Relay has Local Network permission, and that **Work with other Relay computers** is on for both.

### Other Computers lists a computer, but no tabs

The line under its name says why: it isn't on the network, it shares no tabs, or its shared tabs are already open here.

### A button on a shared tab says it didn't run

The automation runs on the computer the tab belongs to. Check that Relay is open there, with the same dashboard, and that both computers have the same version of Relay.

### The question to approve never appears

Check that Relay is open on the other computer. After a request was denied or ran out of time, wait a few seconds and try again.

### A linked computer asks to link again

Linking can end after some updates, or when the computer was removed from the list. Approve it again.
