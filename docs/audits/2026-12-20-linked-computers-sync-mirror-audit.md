# Linked Computers: Synced tabs and Mirror

Audit of Relay 2.4.0 (`26dc1ee`), 20 December 2026. The audit itself changed nothing in the app. The fixes from rounds 1 to 6 were made afterwards.

## Round 1: what changed

Findings marked "(fixed)" below still describe Relay 2.4.0. The line references are from that version.

- **Photos** (P1, P3, P4): the request is signed, and Relay keeps trying until the other computer answers. An edit elsewhere no longer removes a photo. Choosing or clearing a photo on a joined computer also drops the old one, so it can't come back. (P2 followed in round 3.)
- **Lost host** (L1, L2): Live Mode shows a small banner, and the tab stays as it is. The window waits until Live Mode ends. It has a new main choice, "Wait for FOH", and asks about each affected tab in turn.
- **Editing** (E2, E4, E5): a duplicate is an ordinary tab. Undo and simultaneous edits end with the same version everywhere. When two people edit at once, one of the edits is still lost (E3).
- **Mirror** (M1, M2): the host's synced tabs appear under Mirror and in the web browser view. A copy made from such a mirror is an ordinary tab. Closing a mirror no longer freezes other people's.
- **Who is told** (L3, X1, X2): only the host can end a synced tab. Tabs go only to linked computers, and only the host is ever asked to link.
- **Per computer** (L5, T3): values keep coming while settings are open. Live Transcription keeps its input. Console Meters keeps its console, unless this computer also has the one chosen elsewhere.

**Update every linked computer.** Some fixes work only when the other side has them too: values while settings are open need the host updated, and a 2.4.0 computer still obeys any "stopped" message.

**Not tried yet:** two real computers, or an iPad.

## Round 2: what changed

When a joined computer finds the host again, Relay now compares the two versions before either one is replaced (E1).

- **Only one side changed:** that version is kept, and the other computer gets it.
- **Both changed:** Relay asks on the joined computer: use the host's version, keep this computer's version, or decide later. It shows when each was last edited. "Decide Later" leaves the tab as it is; "Reconnect to Host" in the tab's menu brings the question back.
- **In Live Mode** there is only a small banner. The question waits until Live Mode ends.
- **Undo** brings back the version you gave up, if you chose the host's.
- **Until the versions are compared**, nothing passes between the joined computer and the host for that tab. Other linked computers still get changes.
- **Restarting Relay or opening another dashboard** works the same way. An older saved copy of a joined tab no longer counts as a new edit that could replace the host's.
- **Planning Center lists** that refresh on their own don't count as someone's edit here, so they don't cause a question.

Good to know:

- A drop shorter than about eight seconds is still treated as two people editing at once: the newest edit wins (E3).
- While a question waits, the tab gets no changes from the host. That includes the rest of a service in Live Mode.
- If you keep this computer's version, the host's is replaced there without a question.
- The first reconnect after updating may ask once when it isn't needed, because 2.4.0 didn't record who edited when. A computer still on 2.4.0 keeps losing its changes the old way.

## Round 3: what changed

Every computer now keeps its own copy of the photos and documents on a synced tab (P2, P5, P6, P7).

- **Photos and documents chosen in a tile** are collected as soon as the tab arrives, also for tabs that aren't on screen. They keep showing when the other computer sleeps, after a restart, and when the original file is moved or deleted.
- **Any linked computer can send them.** A photo added on a joined computer reaches the host, and an iPad can get it from any computer that has it.
- **Documents** open for real on the other computers, and the page you pick follows. Until the file arrives, or if the other computer still has Relay 2.4.0, the tile shows the still picture.
- **Photos from the photo folder** are checked once a minute while the tile is on screen. A newer photo under the same name replaces the old one. Two hosts with the same file name no longer mix.
- **Pictures are read once**, not at every edit.
- **Keep as Local and Duplicate** keep their chosen photos and documents.

Good to know:

- The copies are in Relay's own permanent folder, and nothing removes them yet. The folder only grows.
- Photos from the photo folder are copied the first time a tile shows them, not before. If you remove one from the folder, other computers keep showing it.
- A photo added on a computer that goes to sleep at once arrives when that computer is back.
- The still picture of a document still travels with every edit, because 2.4.0 computers need it.
- If you change a chosen photo's file in place while Relay is closed, the other computers keep the old one. Choose it again to send it.

## Round 4: what changed

Each computer can now choose Edit or View for each shared tab, and the menus use plainer words (section 7, L4, L6).

**Edit or View**

- **Where:** right-click the tab and choose "View Only on This Computer", or use the Edit / View choice in Tab Settings. The tab then says "View only".
- **In View** the tab keeps updating. You can scroll its lists and move or zoom the canvas. You can't move, change or add tiles, press buttons, open a tile's settings or rename the tab. Keyboard shortcuts, menus and Undo leave it alone too.
- **The choice is kept on that computer only**, also after a restart.
- **A joined computer in View never sends its copy**, and takes the other computer's version after a lost connection. The exception is something you changed there before you chose View: then Relay still asks.
- **A tab's own computer can use View too.** It then only blocks clicks there. The tab still goes to the others.

**Words and menus**

- "Share This Tab for Editing", "Stop Sharing This Tab" and "Leave This Tab" are the same on Mac and iPad, and so is "Reconnect to FOH". "Keep as Local" is now "Keep a Copy".
- Tabs carry a short label: "From FOH", "Not connected", "Not updating" or "View only".
- One "Other Computers" button replaces the two that came and went. It lists each computer and says why when there is nothing to open. It is only hidden when working with other computers is turned off.
- Stopping, or deleting a shared tab, asks first and names the computers that have it open. So does turning off "Work with other Relay computers" while a tab is open elsewhere.
- Deleting a shared tab, or turning sharing off, now tells the other computers (L4).
- When a tab can't be opened or reconnected, Relay says why, and "Not connected" stays until it works (L6).
- The user guide page uses the same words.

Good to know:

- Automations, Companion and MIDI can still work on a tab you only view. View stops the person at that computer, not those.
- The Automation board all tabs share stays open for changes, also when the selected tab is in View.
- Pop-up hints still appear when the pointer rests on a tile.
- Computers still on 2.4.0 keep the old words. They can share tabs with updated ones as before.

## Round 5: what changed

Buttons, team assignments and gear now work, or say why they don't, on a tab from another computer (T1, T2, T4).

**Buttons**

- **The computer the tab belongs to runs the automation.** Press a button on BOH, and FOH runs what's linked to it there, once. Commands set inside the button itself still run where you press.
- **If FOH can't be reached**, the button shows it failed and says why. It stays quiet when nothing was missed.
- **If BOH has its own automation on that button**, BOH runs that one, and FOH doesn't.
- A press counts as a press by a person, so it also works outside Live Mode and during Hold Automations, as on FOH itself.

**Team assignments**

- **The people travel with the tile.** Every computer shows the roster from the computer the tab belongs to, and changes to it follow.
- **A roster chosen on a joined computer travels too**, even when the other computers don't have it.
- **A missing roster is never swapped for another one.** The tile says the roster isn't there. This is also true on tabs that aren't shared.

**Gear**

- **Each computer still chooses its own.** The tile's settings now say so.
- **A wireless, Console Meters, KLANG, RTA, Spectrograph or dB tile** whose gear isn't on this computer shows "Set up on this computer". The Tile Overview says the same.
- **A KLANG tile** keeps its processor, unless this computer also has the one chosen elsewhere. Console Meters already worked this way.

Good to know:

- All of this needs the new version on both computers. With an older one at the other end, the button says so, and a team tile set to the default roster stays empty.
- When both computers change the same roster, the one on the tab's own computer counts.
- ProPresenter, Resolume, NDI and DAW tiles don't show "Set up on this computer". They keep their own messages.

## Round 6: what changed

The rest of the list: E3, E6, E7, E8, M3, M4, M5 and X3.

**Two people editing at once** (E3)

- **Relay keeps both changes.** When a copy arrives that's missing an edit made here, Relay combines the two tile by tile and sends the result back.
- **Only when both changed the same tile**, or both changed the tab's own settings such as its name, does one replace the other. The computer whose change was replaced says so, "FOH's change replaced yours", with Undo. Undo puts its version back as a new change, which the others get.
- To know where the two copies split, each computer keeps the last few versions of every synced tab.

**While a tile's settings are open** (E6)

- A change from another computer to that same tile waits until the settings close or another tile is chosen, and is then combined as above. Changes to other tiles still show at once.

**Smaller fixes**

- **E7:** a new canvas size on the host is sent straight away.
- **M3:** two tabs with the same name both appear in Other Computers and under Mirror.
- **M4:** a renamed tab shows its new name there once typing ends or Tab Settings closes.
- **M5:** in a mirror, team tiles show their people, a web page shows the last picture of it on the host, and a video tile its latest frame while it plays there. A page or video that hasn't been on screen on the host yet still shows a placeholder.
- **X3:** the guide's page on linked computers now says anyone on the network can see the names of shared tabs.

**Checked, not changed**

- **E8:** a Planning Center refresh doesn't count as anyone's edit, so it can't replace anyone's work and brings no notice. Tests show this. Whether two computers keep sending each other refreshes needs the two-computer test.

Good to know:

- Combining and the notice need the new version on both computers. With an older one at the other end, the newer copy wins, as before.

## The short version

Synced tabs and Mirror both work for the simple case: two computers, both awake, one person editing at a time. These are the problems that matter most:

1. **Photos never arrive on a synced tab.** Relay asks for the picture without proving who it is, so the other computer refuses. There are three more problems behind that one.
2. **Edits can disappear without a word.** This happens after a connection drop, after pressing Undo twice, or when two people edit at once.
3. **If the host computer goes to sleep, a blocking window opens on the other computer, even in Live Mode.**
4. **A synced tab never appears under Mirror, and nothing says so.** That is why there was no Mirror button for it.
5. **Buttons on a joined tab can do nothing.** Automations linked to them on the automation board stay on the host.

My advice: fix the small harmful things first, then photos, then build the Edit / View switch. The full order is at the end.

### Words used here

- **Host**: the computer where the tab was first synced.
- **Joined computer**: any computer that opened that tab from the Sync button.

### How to read the findings

- **Severity**: *Breaks a service*, *Confusing* or *Polish*.
- **Size of the fix**: *Small* is a few lines in one place. *Medium* is several files plus tests. *Large* is a new part that needs its own design.
- **How sure I am**: *Tested* means a test shows it. *Modelled* means a test repeats the app's steps using its real version and content checks. *Read* means I followed the code but haven't seen it happen. Two real computers were not used, so every fix still needs a two-computer try.

File references use these short names:

| Short name | File |
|---|---|
| Service | `Dashboard/Helpers/Network Helpers/LANSharedTabsService.swift` |
| Root | `Dashboard/DashboardRootView.swift` |
| Toolbar | `Dashboard/Helpers/UI Helpers/DashboardTopToolbarView.swift` |

The tests are in `RelayTests/SyncedTabReliabilityTests.swift`, for E1 in `RelayTests/SyncedTabReconnectTests.swift`, and for P2 and P5 to P7 in `RelayTests/SyncedFileCopiesTests.swift`. The round 6 tests are in `RelayTests/SyncedTabMergeTests.swift` and `RelayTests/RemoteTabListTests.swift`.

---

## 1. Photos and files

### P1. Photos never show on a joined computer (fixed)
*Breaks a service · Small · Tested*

**You see:** "Loading image…" forever on an Image tile, or no photo on a Person tile.

**Cause:** Relay signs its other requests between linked computers, but not this one. `SyncedFileCache.swift:25` downloads with a plain `URLSession.shared.data(from:)`. The host refuses unsigned requests (Service:3286-3313). The test gets "401 refused" unsigned and "200 OK" for the same request signed.

**Fix:** Build the request with `makePeerRequest` (Service:4703), like the others. Only the computer showing the photo needs the update; a 2.4.0 host already accepts signed requests.

### P2. A photo added on a joined computer stays there (fixed)
*Breaks a service · Medium · Read*

**You see:** Add a photo on BOH to a tab hosted by FOH, and FOH never gets it.

**Cause:** Relay only knows how to ask the host. On the host itself there is nobody to ask: `rebuildSyncedRemoteManifests` (Service:4800) skips the tabs this computer hosts, so `peerBaseURL(for:)` (Service:2124) gives nothing. The list of files a computer can send is also kept in memory only (Service:1429). It is rebuilt when the dashboard opens, and only from files still at their original place.

**Fix:** See "Photos: which way to go" below.

### P3. One missed try and the photo never loads (fixed)
*Breaks a service · Small · Read*

**You see:** Even after P1 is fixed, a photo can stay on "Loading image…" if Relay opened before it found the other computer.

**Cause:** The tile tries once. If the other computer isn't known yet, or the download fails, it stops (`ImageModule.swift:45-57`, `PersonTileView.swift:1039`).

**Fix:** Try again when the other computer appears, and every so often after a failure. After a while say "Waiting for FOH" instead of "Loading image…".

### P4. An edit on one computer can remove the photo from a third (fixed)
*Breaks a service with three or more computers · Small · Tested in part*

**You see:** An iPad on the same synced tab shows "Image not found" after someone on BOH moves a tile.

**Cause:** Before sending a tab, Relay re-reads each picture from its saved place to give it an id (Root:7066-7070). On a computer that didn't add the picture, that place doesn't exist, so the id is replaced with nothing. Person tiles check first (Root:7071-7076); Image tiles don't.

**Fix:** Keep the id the tab already has when the file isn't on this computer.

### P5. A replaced Person photo can stay old (fixed)
*Confusing · Small · Read*

**You see:** You swap `Ann.jpg` for a newer photo with the same name, and the other computer keeps the old one.

**Cause:** Photos from the photo folder are stored by file name only (`PersonTileView.swift:1069`) and never checked again. Photos with the same name from two computers also collide.

**Fix:** Give folder photos a content id, as chosen photos already have.

### P6. Pictures are re-read on every edit (fixed)
*Polish · Small · Read*

**You see:** Possibly small pauses while editing a synced tab with large pictures.

**Cause:** `registerLocalFile` (Service:2109) reads the whole file and works out its id on the main thread, for every picture, each time the tab is sent.

**Fix:** Remember the id until the file's date or size changes.

### P7. Documents arrive as a still picture (fixed)
*Confusing · Medium · Read*

**You see:** A document tile on a joined computer shows one still page. Changing the page on the host doesn't change it.

**Cause:** Only a 1200-pixel picture of the document travels (`DocumentModule.swift:427`), inside the tab itself. The file doesn't. That picture is also sent again with every edit to the tab.

**Fix:** Send documents the same way as photos.

---

## 2. Lost or fighting edits

### E1. Reconnecting throws away your changes (fixed)
*Breaks a service · Medium · Read*

**You see:** BOH loses the network for a while, someone keeps editing there, the network returns, and those changes are gone. No message, and Undo can't bring them back.

**Cause:** After about eight missed checks the tab counts as disconnected. When the host returns, Relay replaces the local copy whatever its version (Root:1417-1432, `forceApplyHostSnapshot` Root:6784). The same happens after restarting Relay (Service:4431-4448). A shorter drop does the opposite and sends your changes (Root:1393-1416). The two rules can also run together and leave the computers showing different things.

**Fix:** If only one side changed, keep the changed one. If both changed, ask: "Keep this computer's version or FOH's?" Always add an undo step first.

### E2. Two computers can quietly end up different (fixed)
*Breaks a service · Small · Read*

**You see:** Two people edit at the same moment. From then on each computer shows its own version, until somebody edits again.

**Cause:** After a joined computer's first edit, Relay believes it always has an edit waiting to go out, because `syncedTabPushTask` is never cleared (Root:6821, 6988, 7003). It then ignores the host's version whenever the two have the same number.

**Fix:** Clear that marker once the edit is sent.

### E3. Two people editing different tiles: one edit is lost (fixed)
*Breaks a service · Large · Read*

**You see:** FOH moves the clock while BOH changes a title. One of the two changes vanishes.

**Cause:** The whole tab is sent each time and the newest wins. The message that used to tell you was removed (comment at Root:6854); now only a coloured ring shows that someone else is editing.

**Fix:** First (small): say "FOH's change replaced yours", with Undo. Later (large): combine changes tile by tile. The Edit / View switch makes this much rarer.

### E4. Duplicating a synced tab starts an endless loop (fixed)
*Breaks a service · Small · Modelled*

**You see:** After Duplicate Tab on a synced tab, the other computer flips between the two copies, and both computers keep sending.

**Cause:** The copy keeps the original's sync identity (`var newTab = sourceTab`, Root:9056). Relay tracks changes once per synced tab (Root:6945), so the two copies each look edited on every pass. In the test both version numbers climb forever with no edits.

**Fix:** Make the copy an ordinary, unsynced tab.

### E5. The second Undo in a row is undone (fixed)
*Breaks a service · Small · Modelled*

**You see:** Press Undo twice on a synced tab. The second one comes back about a second later. Undo right after someone else's edit can do the same.

**Cause:** Undo restores the tab with its old version number, then adds one (Root:6963). The other computer already has a higher number, so its copy wins.

**Fix:** Number each change from the highest version seen so far, not from the one stored in the tab.

### E6. Changes arrive while you are typing in a tile's settings (fixed)
*Confusing · Medium · Read*

**You see:** Settings can jump or change under your hands.

**Cause:** Relay stops *asking* for changes while the settings panel is open (Root:6653), but changes *sent* to it are applied at once (Root:1316).

**Fix:** Hold incoming changes for the tile being edited, then apply or ask.

### E7. A new canvas size isn't sent (fixed)
*Confusing · Small · Tested*

**You see:** You change the canvas size on the host, and nothing happens elsewhere until another edit.

**Cause:** Canvas size is left out of the check that spots changes (`DashboardCoreModels.swift:763`).

**Fix:** On the host, count it as a change.

### E8. Planning Center updates may count as edits (checked)
*Possible problem, not proven · Medium*

Planning Center lists are saved inside the tab (Root:1904-1915, `PCOTileView.swift:5926-5930`). If two computers fetch slightly different answers, each looks like an edit and could replace the other's work. Check this on two computers before changing anything.

---

## 3. What does and doesn't travel with a synced tab

### T1. Buttons on a joined tab may do nothing (fixed)
*Breaks a service · Medium · Read*

**You see:** A Button on FOH's tab runs an automation. Press the same button on BOH and nothing happens, with no message.

**Cause:** Tabs normally use the dashboard's shared automation board. That board isn't part of the tab, so it isn't sent. The joined computer looks for the links on its own board (`GraphAutomationRuntime.swift:231-240`) and finds none. Actions set inside the button itself do travel.

**Fix:** Pass the press to the host and run it there. If the host can't be reached, say so on the button.

### T2. Gear choices don't follow, and nothing says so (fixed)
*Confusing · Medium · Read*

**You see:** You change a wireless tile to another channel on FOH. BOH keeps the old channel.

**Cause:** This is on purpose: each computer keeps its own ProPresenter, Shure, Sennheiser, Resolume, NDI, DAW and audio input choices (`SyncedConnectionConfig.swift:24-98`). But the tile never tells you. A joined computer without that gear set up can also show an empty tile.

**Fix:** Mark these settings "This computer only", and show "Set up on this computer" when the gear is missing. Reconsider whether a wireless channel should follow when both computers have the same receiver.

### T3. Live Transcription can switch to the wrong microphone (fixed)
*Breaks a service · Small · Tested*

**You see:** An edit on FOH changes which input BOH transcribes.

**Cause:** Live Transcription was left out of the list in T2.

**Fix:** Add it. Check Console Meters at the same time.

### T4. Team assignments can show the wrong roster (fixed)
*Breaks a service · Medium · Read*

**You see:** A roster team tile on a joined computer shows nobody, or people from a different roster.

**Cause:** Rosters aren't sent. When the chosen one is missing, Relay picks the first people roster on that computer (`RosterTeamAssignmentsModule.swift:157-162`).

**Fix:** Send a copy of the roster with the tile, as the Roster Picker tile already does. Never swap in another roster.

---

## 4. When a computer sleeps, quits or leaves

### L1. A blocking window can open during a service (fixed)
*Breaks a service · Small · Read*

**You see:** The host sleeps or loses the network. About eight seconds later a window covers the other computer. It can't be closed without choosing, and "Keep as Local" and "Remove" both end syncing for that tab.

**Cause:** The window (Root:6079-6105, 11801) ignores Live Mode. The similar Mirror message already becomes a small banner in Live Mode.

**Fix:** In Live Mode show a small banner and keep the tab as it is. Outside Live Mode add a "Wait for FOH" choice, and make it the main one.

### L2. Only one lost tab is reported (fixed)
*Confusing · Small · Read*

**You see:** Two synced tabs lose their host, and you are told about one.

**Cause:** A second message is dropped while the first is open (Root:1324, 1368).

**Fix:** List all affected tabs in one message.

### L3. One computer leaving can end the tab for others (fixed)
*Breaks a service with three or more computers · Small · Tested*

**You see:** The iPad stops syncing, and BOH says "host stopped sharing" though FOH is fine.

**Cause:** A computer that leaves tells everyone "stopped" (Root:8908, Service:2131), and the receiver doesn't check that the message came from the host (Service:3380-3392).

**Fix:** Accept "stopped" only from the host.

### L4. Deleting a hosted tab looks like a fault (fixed)
*Confusing · Small · Read*

**You see:** Delete a synced tab on FOH, and BOH says "The host is offline."

**Cause:** Deleting sends no "stopped" message (Root:8847). Turning off "Work with other Relay computers" doesn't either (Service:2133).

**Fix:** Send the message in both cases. Warn the host first: "BOH has this tab open."

### L5. Values go blank while settings are open (fixed)
*Breaks a service · Small · Tested*

**You see:** Open a tile's settings or the automation board on BOH for a few seconds, and values that come from FOH disappear.

**Cause:** BOH stops checking in while settings are open. After four seconds FOH forgets it and refuses the values (Service:2989-3002, 1384). BOH then clears them (Service:4621).

**Fix:** Let asking for the values count as checking in.

### L6. Joining can fail in silence (fixed)
*Confusing · Small · Read*

**You see:** You choose a tab to join, or press Reconnect, and nothing happens.

**Cause:** If the tab can't be fetched the code just stops (Root:8986, 8942). Reconnect also removes the red warning before it knows the result.

**Fix:** Say what went wrong, and keep the warning until it works.

---

## 5. Mirror

### M1. Synced tabs are never offered as mirrors (fixed)
*Confusing · Small · Read*

**You see:** FOH has one synced tab shared with BOH, and no Mirror button.

**Cause:** Synced tabs are filtered out of the mirror list (Root:6691). The button hides when the list is empty (Toolbar:2603-2628). The Linked Computers page shows "1 synced tab" but never mentions the rule.

**Fix:** Let the host's synced tabs appear under Mirror too. The same filter keeps them out of the web browser view; change both together.

### M2. Closing a mirror freezes other people's mirrors (fixed)
*Breaks a service · Small · Read*

**You see:** FOH looks at a mirror and closes it. Computers and browsers watching FOH stay on the last picture, with no warning.

**Cause:** Closing a mirror also stops this computer from drawing pictures for others (Root:1299-1300). It starts again only when a mirror is opened, sharing is switched, or the dashboard reopens.

**Fix:** Don't stop that job there.

### M3. Two tabs with the same name: one is missing (fixed)
*Confusing · Small · Read*

**Cause:** The list keeps one tab per computer and name (Service:4751).

**Fix:** Use each tab's own id.

### M4. The mirror list can lag behind (fixed)
*Polish · Small · Read*

**You see:** A renamed tab keeps its old name in the Mirror list until another edit.

**Cause:** Updates are skipped while settings are open, and not sent when they close (Root:6560, 1531).

**Fix:** Send the list when settings close.

### M5. Some tiles can be blank in a mirror (fixed)
*Confusing · Medium · Read*

**Cause:** The mirror is drawn separately from the screen, without rosters (Root:6503) and without waiting for web pages, video or downloaded photos.

**Fix:** Give it the rosters. For web and video, show the last picture the host had.

---

## 6. Privacy

### X1. Synced tabs are sent to computers that aren't linked (fixed)
*Privacy problem · Small · Read*

**You see:** Nothing, which is the problem. Every edit to a synced tab is sent, unencrypted, to every Relay found on the network. Unlinked ones refuse it, but it has already reached them.

**Cause:** Three senders go through all known computers without checking the link (Service:2066, 2099, 2137). The old pairing code, if one is set, goes along (Service:4735).

**Fix:** Send only to linked computers.

### X2. Reconnecting can ask strangers to approve a link (fixed)
*Confusing · Small · Read*

**You see:** An unrelated computer gets a surprise link request, and Reconnect seems stuck.

**Cause:** If the host doesn't answer, Relay tries every other computer and asks to link with each (Service:2333-2361).

**Fix:** Ask only linked computers, and only the host when joining for the first time.

### X3. Tab names are visible to anyone on the network (noted in the guide)
*By design · Read*

Names of shared and synced tabs can be seen without linking (Service:3004, 3187). That's fine on a private network. It deserves one sentence on the Linked Computers page.

**Checked and fine:** Apart from the pictures in P1, I found no other unsigned request that should be signed. Addresses in the newer IPv6 style are also recognised correctly.

---

## 7. Wording and layout (fixed)

Severity for all of these is *Confusing*. Together they are a *Medium* piece of work.

| Today | Problem | Suggestion |
|---|---|---|
| "Sync This Tab", "Make Synced Tab", "Disconnect from Sync" (Mac), "Stop Syncing" (iPad) | Four names for one switch (Toolbar:2455, 3321; `DashboardTabSettingsView.swift:251`) | "Share This Tab for Editing" and "Stop Sharing This Tab"; on a joined computer "Leave This Tab" |
| Host chooses "Disconnect from Sync" | Ends it for everyone with no question (Toolbar:2447) | Ask: "Stop sharing? BOH keeps a copy but won't get changes." |
| "Host", "subscriber", "Keep as Local" | Technical words | Use the computer's name: "FOH's tab"; "Keep a Copy" |
| "Reconnect to Host" only on Mac | Missing from the iPad menu | Same menu on both |
| "paired devices" and "linked computers" | Two names for one thing (`DashboardTabSettingsView.swift:255`) | "linked computers" everywhere |
| Tab icons: chain, arrows, Wi-Fi; only the colour shows trouble | Hard to learn, and colour alone isn't enough | Add a short label: "From FOH", "Not connected", "View only" |
| "1 synced tab" and "2 shared tabs" | "Shared" here means mirror (`DashboardLANSettingsView.swift:417-418`) | "1 tab to edit together · 2 tabs to view" |
| Sync and Mirror are separate buttons that vanish when empty | No way to find out why | One "Other Computers" button that stays, lists each computer, and gives a reason when it's empty |

Left-over code for "This tab mirrors another device" can never appear and can be removed.

---

## Your request: an Edit / View switch (built in round 4)

**What it does:** Each computer chooses, for each synced tab, **Edit** or **View**. In View you can't move or change tiles, press buttons or operate controls. The tab keeps updating. The choice stays on that computer and changes nothing for anyone else.

**How I'd build it** (*Medium*):

- Save the choice on this computer, outside the tab, so it never travels.
- In View, block all clicks on tiles, hide the settings panel and reject dropped tiles.
- In View, never send this computer's copy. That rules out accidental changes, not just clicks.
- Always accept the host's version, so most of the conflicts in section 2 can't start here.
- Put the switch in the tab's right-click menu and in Tab Settings, with a "View only" label on the tab.

**One difference from Mirror you should know about:** Mirror shows a *picture* of FOH's screen. A synced tab in View is drawn by BOH itself. ProPresenter, wireless and audio tiles still need to be set up on BOH (see T2). On the good side, it stays sharp and keeps showing when FOH sleeps.

So I recommend both: the View switch, **and** offering synced tabs under Mirror (M1), for computers without the gear set up.

## Photos: which way to go

| | A. Fix the download | B. Every computer keeps its own copy |
|---|---|---|
| Photos show while the other computer is on | Yes | Yes |
| Photos show when it's asleep or gone | Only those already loaded, until macOS clears them | Yes |
| Works if the original file is moved or deleted | No | Yes |
| Photo added on a joined computer reaches everyone | Only while that computer is on | Yes, once it has been copied |
| Size of work | Small to medium | Medium |

**I recommend B, with A's small fix first.** A dashboard used in a service shouldn't depend on another computer being awake, and only B gives you that.

Two details matter:

- **Don't put pictures inside the tab itself.** The whole tab is sent on every edit, and anything over 16 MB is refused without a message (`HTTPRequestLimits.swift:6`). The tab should carry only the picture's id. Each computer then collects the picture once, signed, from any linked computer that has it.
- **Keep the copies in Relay's own permanent folder.** Today they are in a temporary one that macOS may empty (`SyncedFileCache.swift:11`). Never delete a picture just because the open dashboard doesn't use it.

B also covers folder photos (P5) and can carry documents (P7).

---

## Recommended order of work

**Round 1: small fixes that stop harm.** Done.
1. Photos: sign the download and try again (P1, P3, P4).
2. No blocking window in Live Mode (L1, L2).
3. Duplicate makes an ordinary tab (E4).
4. Mirrors don't freeze (M2), and synced tabs appear under Mirror (M1).
5. Undo and simultaneous edits settle properly (E2, E5).
6. Only the host can end a tab (L3), and tabs go only to linked computers (X1, X2).
7. Values stay while settings are open (L5), and the microphone stays put (T3).

**Round 2: edits survive a dropped connection** (E1). Done. Two people editing at the same moment can still lose one edit (E3).

**Round 3: photos kept on every computer** (option B: P2, P5, P6, then P7). Done.

**Round 4: the Edit / View switch, with the new wording** (section 7, L4, L6). Done.

**Round 5: buttons, rosters and gear on joined tabs** (T1, T2, T4). Done.

**Round 6: the rest** (E3, E6, E7, M3, M4, M5, X3, and a check of E8). Done.

Before a release, try it on two real computers. Include putting the host to sleep, unplugging its network and restarting it.

## Decisions for you

1. Photos: B with A's fix first? (Yes. Built in rounds 1 and 3.)
2. Should synced tabs also appear under Mirror? (Built in round 1, because it was on that list. Easy to take out.)
3. In View, should scrolling a long list still work? (Built in round 4 as I recommended: scrolling and zooming work, everything else is blocked. Easy to change.)
4. When both sides changed during a drop, should Relay ask, or should the host always win? (Built in round 2 as I recommended: it asks, after Live Mode.)
5. Should a wireless channel follow when both computers have the same receiver? (Not built. Then a change on a joined computer would also change the host's live tile. I recommend leaving it as it is.)

## Two-computer test on campus (2026-12-21)

The test copy ran on this Mac and on BOH, with only test copies able to see each other.

- Section 10, step 1 passed: edits went both ways. Step 2 mostly passed on the first try: an open tile's settings stayed put while the other computer changed the same tile, and after a restart Relay asked which version to keep, as designed.
- Second run, both computers on the switch fix: step 2 passed ("Media Manager's change replaced yours", and Undo brought BOH's text back on both). Step 3 passed (the open settings stayed put, then showed the other computer's text with no message). Step 4 passed (BOH followed a new canvas size within seconds). Step 5 mostly passed: both tabs called "Same name" were listed and showed FIRST and SECOND, a renamed tab showed its new name, and the web page tile showed a picture of the page. **The team tile was blank** (see below).
- **Found and fixed: the "Work with other Relay computers" switch.** Turning it off and back on left the computer unreachable until Relay was quit and reopened: nothing answered on its port and it was gone from the network, while Settings still said "Connected". It happened three times, on both computers. Many parts of the sharing service read the setting on the way (handing over the shared tabs does, straight after the switch), and only the settings watcher started listening again. By the time the watcher ran, the setting looked unchanged, so it did nothing. Now whichever part reads a change first acts on it. Two new tests flip the switch the way the dashboard does; both failed before the fix.
- **Found and fixed: closing a tile's settings with the cursor still in its text.** Relay then acted as if someone was still typing: it held back every change to shared tabs, and stopped checking for the other computer's, until another text box was used and left. First seen on BOH through Screen Sharing; the second run showed it on this Mac too, with its own keyboard. The text box is taken away with the cursor in it, and the Mac never says editing ended; now Relay asks the windows whether a text box still has the cursor once the settings close. Tried on both computers: an edit closed this way reached the other one within seconds, both ways.
- **Found and fixed: team tiles were still blank in View.** Round 6 handed the rosters to the picture, but the people sit in a scrolling list, and the picture-taker draws scrolling lists empty. The picture now gets the rows without the scrolling list; BOH's View showed Ann, Bob and Cleo. In that run the name cards came out light grey instead of dark, because the picture-taker can't draw their frosted background. Fixed after 2.4.1: the picture gets a plain fill in its place, in the host's light or dark appearance. Not yet seen between two computers.
- When this Mac's network address changed, BOH took a few minutes to reconnect.

## What was checked, and what wasn't

- I read the sharing service, the dashboard, tab bar, settings and tile code.
- During the audit, 73 tests ran cut off from the network and from Relay's real settings. All finished as expected.
- After round 1 the whole test suite ran the same way: 3611 tests. Only the two that always fail outside the app failed. Each new test was also run with its fix taken out, and failed as it should.
- After round 2 it ran again: 3628 tests, with the same two failures. The new tests were also run with the fixes taken out, and the faults showed up.
- After round 3: 3639 tests, with the same two failures. Each new test was also run with its fix taken out, and failed as it should.
- After round 4: 3664 tests, with the same two failures. The new tests were seen to fail before the round 4 code was written.
- After round 5: 3691 tests. The same two failed, and one more that looked for "771" in a file full of random IDs, which can contain it by chance. That test now looks for the whole number. The new tests were seen to fail before the round 5 code was written, except the last two (sending a press, and the message on the button).
- The Mac and iPad apps both build.
- Round 5's team tiles and gear notes were seen on screen in the test copy, on one computer. Nothing was tried between two computers.
- After round 6: 3747 tests, with the same two failures. The Mac and iPad apps both build.
- Round 6: the E7, M3 and E6 tests were seen to fail before their fixes. The combining tests were checked by breaking the combining on purpose: they failed. The E8 check needed no change. M4, M5 and the notice itself are screen code, and weren't seen on screen.
- The banners, both new windows, the mirror list and everything new in round 4 (menus, labels, the Other Computers button, Tab Settings) were not seen on screen. Tests cover the rules behind View, the click blocking on a Mac and the wording. They don't cover the dashboard's menus and shortcuts in View, or touch on an iPad.
- No test covers the fix for M2, the step where the dashboard carries out the choice between two versions, or how the photo and document tiles look while they wait.
- Only test copies of Relay were opened. BOH ran one with your OK; no real dashboard or gear was touched.
- Not done: an iPad run, or timing of P6. The two-computer run (above) covered section 10 steps 1 and 2.
- After the switch fix: 3749 tests, with the same two failures. After the typing and team tile fixes: 3754 tests, with the same two failures; the iPad build succeeds.
