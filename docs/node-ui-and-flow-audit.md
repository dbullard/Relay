# Automation nodes: UI and flow audit (2026-12-05)

- **Branch:** `claude/node-ui-flow-audit`, cut from `main` at 4ed7e79. Worktree `.claude/worktrees/node-ui-flow-audit`.
- **State:** groups A, B and C are fixed on this branch (not yet committed), with tests in `RelayTests/NodeFlowFixesTests.swift`. The other groups are still open.
- **Scope:** every node in the Automation view, covering:
  - how it is drawn (chrome, ports, wires, settings, the Add Node list);
  - how it is created, linked, validated, executed, saved and reloaded.
- **Method:** I read the code against the house rules (`ui-rules`, `apple-design`, `swiftui-expert` with `latest-apis.md`). Every claim below has file:line evidence. Nothing was run against hardware.
  - I traced the flow findings by reading the code. None has a failing test yet. Each runtime fix gets a test first.
  - Line numbers are at 4ed7e79. Paths are under `Dashboard/`.
- **Overlap with other work:**
  - `docs/console-control-audit.md` covers console protocols. I don't repeat its findings.
  - Its two graph-side problems are **already fixed on main**:
    - Scene recall is now gated on `supportsStandardConsoleActions` / `supportedStandardActionKinds`, not on mute, level or pan (`Automation/GraphAutomationRuntime.swift:2642-2644`, `Automation/UI/ConsoleGraphNodeView.swift:1679-1691`).
    - Console actions now post a real `ConsoleExecutionResult` (`GraphAutomationRuntime.swift:2403-2415`).
  - Problem R1 below is a different console-action bug that the audit did not cover.
  - The console node's UI is being reworked on `claude/console-node-ui`. Fix group G touches `ConsoleGraphNodeView.swift`, so it must be coordinated with that branch.
  - The earlier sessions `ui/house-rules-pass`, `feat/mode-aware-overview` and `feat/prune-inert-nodes` are merged. S9 corners, most I6 labels, and the inert canvas nodes are done; I don't list them again.

## How a flow runs (for reading the findings)

1. **Firing.** A trigger fires in one of three ways:
   - the runtime synthesises it from an OSC, MIDI, keystroke, transcription, dB, PCO, ProPresenter or app-state event;
   - the poller fires it (Time, Shure, Sennheiser: `GraphRuntime.swift:40-251`);
   - a node view posts it (Manual, Button).
   Either way, `TriggerNodeNotifications.fired` reaches `handleTriggerFired` (`GraphAutomationRuntime.swift:1572`).
2. **The flow.** `runDownstreamActions` copies the graph once and starts a `@MainActor` task (`:1684-1719`). The task calls `executeGraphFlow` (`:1810`), which:
   - starts any linked console's Send binding and its Qu, DiGiCo or Standard actions (`:1824-1848`);
   - sets any downstream Variables;
   - walks each downstream link in order, recursing through Delay, Repeater, If/Else, Merge, Toggle, Counter, Sequence and Latch.
3. **Saving.** At the end, the changed copy is merged back into the document (`mergedGraphPreservingEditorState`, `:181-258`).
4. **Data.** Source → receiver data links are `.patch` links. Data is pulled when needed through `GraphRuntime.resolveTextValues` (`GraphRuntime.swift:269`).

---

## Part 1: Broken or unreliable flows

### High

**R1. Branch nodes run console actions on every branch, not only the branch that fired.** *Fixed (group A): the console runners take the firing port, and links only run forwards (R15).*
- **Where:** `executeGraphFlow` gets the firing `sourcePortId`, but passes only the node id to the three console runners:
  - the calls are at `GraphAutomationRuntime.swift:1844-1846`;
  - the runners are at `:2421`, `:2454` and `:2559`;
  - they use `directLinkedConsoleNodeIds(graph:sourceNodeId:)` without the port (`:2330-2353`).
  That helper also treats links as undirected: `if toId == sourceNodeId { neighborNodeIds.insert(fromId) }` (`:2350`).
- **Failure:**
  - If/Else **true** → Console A (recall scene 1), **false** → Console B (recall scene 2). Every evaluation recalls both scenes.
  - The same happens on the outputs of Toggle (on/off), Sequence (steps), Button nodes with several buttons, Word Trigger rules, and Smart Light (success/failure).
  - A Repeater with 2 outputs runs a linked console's actions twice per repeat (`:1924-1938`).
- **Fix:**
  - Pass `sourcePortId` into all three runners.
  - Make the neighbour lookup directed (from → to only).
  - Tests: If/Else true/false with two consoles, Toggle on/off, and a Repeater with 2 outputs, each counting connector calls.

**R2. Shared automation (the default for new tabs) can't read its source nodes' values while the Canvas view is showing.** *Fixed (group B): values are read from the graph the flow is running, as it stands at that moment.*
- **Where:**
  - New tabs default to `.universal` (`DashboardCoreModels.swift:314`).
  - `makeExecutionContext` passes the *raw* tab to the value lookups (`GraphAutomationRuntime.swift:1770-1806`).
  - `GraphRuntime.resolveTextValues` finds source nodes in `tab.graph` (`GraphRuntime.swift:277`, and the variable lookup at `:565-587`).
  - In shared mode, `tab.graph` is the tab's private graph, not the shared one, so the instance isn't found and nothing comes back.
  - `evaluateCondition` already works around this with `resolvedTab.graph = graph` (`:2184-2185`). The execution context doesn't.
- **Which tab the runtime sees depends on who registered last:**
  - Canvas mode registers the raw tab (`DashboardRootView.swift:3839`, `:4224`, `:4237`, `:4246`).
  - The always-mounted graph view registers the resolved tab (`Automation/UI/GraphDashboardView.swift:3844`, `:6736`).
  - So the bug comes and goes.
- **Failure:** a Static Label, Roster Value, Console/Wireless Channel Name or Variable linked into these destinations sends nothing or falls back:
  - Shure Wireless (`GraphActionExecutor.swift:460`);
  - Sennheiser Wireless (`:624`);
  - Smart Light (`:1004`).
- **Fix:**
  - Copy the `evaluateCondition` approach into `makeExecutionContext`: `var t = tab; t.graph = graph`.
  - Test: a universal-mode tab with an empty private graph and a Static Label → Shure Send in the shared graph. Assert the label is resolved.

**R3. Duplicate Tab loses every link and position between Automation-only nodes, and most of their settings.** *Fixed (group C): `DashboardGraph.duplicatedForTab` gives every node (graph-only, canvas-backed, Button trigger, tile) its new id everywhere the saved graph holds it.*
- **Where:** `duplicateTab` (`DashboardRootView.swift:8793-8962`).
  - Links are kept only if *both* ends are tiles (`compactMap { guard let newFrom = tileIdMap[...] ... }`, about `:8930-8941`).
  - Layouts are kept only for tile ids (`:8918-8927`).
  - Node instances get new ids, but only some per-node settings are re-keyed. These are **not** re-keyed, so they stay under the old ids:
    - Variable, If/Else, Delay, Toggle-state siblings (Counter, Sequence, Latch);
    - Qu, DiGiCo and Standard console actions, console device, console Send binding;
    - Vista, Shure and Sennheiser Send, Smart Light, App Control, LAN Notify, ProPresenter (trigger and action);
    - App State, PCO, Roster, Static Label, Console/Wireless label sources.
- **Failure:** in a private-automation tab, Duplicate Tab gives a copy whose Automation nodes are stacked at default positions, unlinked, and mostly reset to defaults.
- **Fix:**
  - Re-key every `…ByNodeId` dictionary and every node id embedded in port ids (`node:`, `repeater:`, `condition:`, `toggle:`, `sequence:`, `button:`, `wordTrigger:`, `smartlight:`, `currentTime:`).
  - Remap link endpoints through both id maps, and keep instance layouts.
  - A reflection-free helper on `DashboardGraph`, with a test that every stored `…ByNodeId` property is covered, keeps this from drifting again.

**R4. The People node's "Custom" source is not saved.** *Fixed (group C), plus a test that every stored graph property is saved.*
- **Where:** `peopleSourceByNodeId` is a stored property (`GraphTypes.swift:2231`) but has no `CodingKey`, decode or encode line (`:2313-2490`).
- **Failure:**
  - Set a People node to Custom, save, and reopen: it is back on PCO.
  - Linked consoles then get PCO assignments plus custom entries filtered by team (`GraphDashboardView.swift:3328-3341`), not the custom list.
  - This is silent: the picker simply shows PCO again.
- **Fix:** add the key to `CodingKeys`, decode and encode. Test with an encode/decode round trip.

**R5. A Delay or Repeater holds up the other branches from the same node.**
- **Where:** `executeGraphFlow` walks downstream links one after another and `await`s each Delay sleep and Repeater loop inline (`GraphAutomationRuntime.swift:1867-1939`; sleeps at `:1894` and `:1928`).
- **Failure:** a trigger is linked to Delay 5 s → A and also directly to B. If the Delay link was made first, B runs 5 s late.
  - Which branch waits depends on the order the links were drawn in, which users can't see.
  - A Repeater ×10 at 250 ms holds its sibling branches for 2.5 s.
- **Fix:**
  - Run each downstream connection that can sleep in its own child task (a `TaskGroup`, or `Task` per connection). Keep sequential order only *inside* a branch.
  - Test: trigger → [Delay 200 ms → A, B]. B must run before A.

### Medium

**R6. Flows use a copy of the graph from when they started, so they lose state after a Delay or Repeater.**
- **Where:**
  - Each flow takes `baselineGraph` once (`GraphAutomationRuntime.swift:1694-1696`, `:1749-1751`) and changes its own copy.
  - Toggle, Counter, Sequence, Latch, Variable and If/Else read state from that copy (`:1907-2068`).
  - The end-of-flow merge copies the flow's variable values and stateful-node state over the document (`:198-256`).
  - Set Variable writes through a notification straight into the document (`:1257-1271`), so a later merge from an older copy overwrites it.
- **Failures:**
  - Trigger → Delay 1 s → Counter (threshold 3). Fired 3 times within 1 s, the counter ends at **1**, because each flow counts from 0.
  - Trigger → Set Variable X = 5, and → Delay → If/Else on X. The If/Else sees the old X, and the merge then puts the old X back.
- **Fix:**
  - Read stateful-node and variable state from the latest document at the moment of use, not from the copy taken at flow start.
  - Merge back only the fields this flow changed.
  - Tests for both failures above.

**R7. The Current Time source gives nothing through a link, and it rewrites the document every second.**
- **Where:**
  - `resolveTextValues` has no `source.currentTime` case (`GraphRuntime.swift:281-336`), so links from it resolve to nothing.
  - The "synthetic variable slot" is stored under the Current Time node's own id (`GraphDashboardView.swift:8027-8038`, with the comment "so patch resolution works"). Lookup switches on the instance key, so it never reaches that slot.
  - The value is only reachable as a `{{_currentTime_xxxxxx}}` token, and it fills the variable pickers.
  - The default format is HH:mm:ss (`GraphTypes.swift:1458`). The runtime writes the new value into the graph every second (`GraphAutomationRuntime.swift:1534-1552`), so the document re-renders and autosave is scheduled every second. The comment above it assumes most formats change once a minute.
- **Fix:**
  - Add a `source.currentTime` case that formats `Date()` on read.
  - Stop storing the value in the graph. Migrate away the synthetic variable entries.
  - Test: Current Time → Variable resolves a time string.

**R8. The dB Threshold trigger doesn't pass its level on.**
- **Where:** the dB trigger posts `"value": metricValue` (`GraphAutomationRuntime.swift:1105-1117`), but the payload reads `TriggerNodeUserInfoKeys.payloadNumber` (`:1721-1732`).
- **Failure:** an If/Else on "Payload number" after a dB trigger always reports "Payload number: <missing>" and takes **false**. A number Variable linked from it is cleared.
- **Fix:** also post `payloadNumber` (and a text form). Add a test.

**R9. Echo suppression drops Repeater output.**
- **Where:**
  - MIDI Send drops a second send within 0.3 s, and Show Notification within 0.6 s (`GraphActionExecutor.swift:150-152`, `:322`, `:804`).
  - The Repeater's default gap is 250 ms (`GraphTypes.swift:996`).
- **Failure:** Repeater ×4 → MIDI Send sends 2 of 4 messages, and Repeater ×4 → Notify shows 2. Nothing says the others were dropped.
- **Fix:** suppress only true duplicates (the same trigger event reaching the node twice, keyed by an event id carried in the payload), not repeated intentional fires.

**R10. A console's Send binding can only pick triggers linked straight to it, though other links are accepted.**
- **Where:**
  - The editor lets Delay, Repeater, If/Else, Merge and Smart Light link to a Console (`Automation/GraphPorts.swift:91-92`).
  - The Send binding picker lists only direct trigger nodes (`GraphDashboardView.swift:9312-9324`).
  - The runtime requires `assignmentsTriggerNodeId == sourceNodeId` (`GraphAutomationRuntime.swift:1826-1834`).
- **Failure:** with Trigger → Delay → Console, the console's "Send names / snapshots" can't be bound. The link is drawn, but it sends names only if Standard actions happen to be set up.
- **Fix:** offer every upstream event node in the picker, so "→ Delay" is allowed.

**R11. Private-automation tabs run only while they are selected.**
- **Where:** `tabsToProcess` returns just the selected tab on the main thread (`GraphAutomationRuntime.swift:153-166`), and every trigger handler loops over it.
- **Failure:** a private tab's Time, OSC, MIDI or keystroke trigger stops firing while another tab is open. Shared automation keeps working.
- **Fix:** this may be intended; decision J below. If it is intended, say so on the trigger nodes of private tabs. If not, process every private tab plus the shared graph once.

**R12. A Vista destination fails silently.**
- **Where:**
  - Without a config, the destination returns without a word (`GraphAutomationRuntime.swift:2110`).
  - A missing host or port only prints (`VistaIntegration.swift:280-283`).
  - The OSC send result is ignored (`:288-291`).
- **Fix:** report run status the way OSC Send does (`GraphActionRunStatus`, shown with `GraphActionRunStatusRow`).

**R13. Two paths into a Merge run its downstream twice.**
- **Where:** cycle protection is per path (`visited` passed down, `:1819-1821`). There is no per-event check.
- **Failure:** Trigger → If/Else; both branches → Merge → Notify. That's fine, because one branch fires. But Trigger → A and Trigger → Delay → Merge, with Trigger → Merge too, runs Merge's actions twice for one event.
- **Fix:** decide what Merge means (decision J). The usual choice is "once per trigger event": carry an event id in `GraphTriggerPayload` and skip a node that already ran for it.

### Low

- **R14. Lowering a Sequence's step count leaves state and links out of range.**
  - The step count is clamped (`ModuleGroupNodeView.swift:1472`), but `currentStep` isn't. The card shows "5 of 3".
  - The next fire goes to the hidden port for step 5 (`GraphAutomationRuntime.swift:2014-2022`), which can still hold a link.
  - **Fix:** clamp `currentStep`, and remove or flag links on removed ports.
- **R15. Wireless and dB triggers fire on level, not on change.**
  - They fire again every cooldown while the condition holds (`GraphRuntime.swift:115-117`, `:180`; `GraphAutomationRuntime.swift:1093-1103`). With cooldown 0 they fire every second.
  - **Fix:** fire on change by default, with an optional "repeat every N s". Or enforce a minimum cooldown.
- **R16. Trigger views post every fire twice.**
  - They post both the legacy `.triggerNodeDidFire` and `.fired` (`TriggerGraphNodeView.swift:796`, `:1013`, `:1294`).
  - The legacy path ignores rule and button ports (`GraphAutomationRuntime.swift:1652-1682`). The 0.2 s duplicate check hides it today.
  - **Fix:** remove the legacy post and observer.
- **R17. Dead code and a slow lookup.** These are unused:
  - `downstreamActionInstances`, `downstreamVariableNodeIds`, `downstreamRepeaterNodeIds`, `downstreamDelayNodeIds` and `actionsDownstream(ofRepeater:/ofDelay:)` (`GraphAutomationRuntime.swift:2812-2936`);
  - the `action.sendAllConsoles` branch in `GraphActionExecutor.execute` (`:221-271`). It can't be reached, because `executeActionNode` handles that key first (`GraphAutomationRuntime.swift:2079-2095`).

  Separately, `externalDeviceIdForConsoleNode` reflects the whole graph with `Mirror` on every console action (`:2749-2810`). It could read `consoleDeviceIdByNodeId` directly.
- **R18. The Latch trigger picker uses `ForEach(id: \.0)`.**
  - When one node links twice (a node with several buttons), the ids repeat (`ModuleGroupNodeView.swift:1531`, `:1539`).
  - **Fix:** de-duplicate first.
- **R19. Show Notification and Send LAN Notification never report a result.**
  - App Control's result appears only in the Automation view (`GraphDashboardView.swift:3933-3950`). Fine for a local banner, but the node never confirms a LAN send.

---

## Part 2: Node UI against the house rules

The graph is in good shape in several ways:
- wires are drawn in one `Canvas`;
- event links are solid and data links dashed, so colour isn't the only cue (`GraphDashboardCanvasView.swift:449-523`);
- run results are written on the node (`GraphNodeChrome.swift:204-265`);
- every node has "Connect to …" accessibility actions;
- Live Mode asks before writing to hardware;
- corners are continuous throughout.

The problems are mostly consistency and a few mechanical misses.

### Medium

**U1. Node chrome is drawn five ways (U11 similarity, U8 appeal).**
- **The five ways:**
  - **Action and Console** use `GraphNodeChromeContainer`: padding 14, fill white 6%, 1 pt category border (`ActionGraphNodeView.swift`, `ConsoleGraphNodeView.swift`).
  - **Trigger** draws its own: padding 12, fill white 8% + 3% highlight (`TriggerGraphNodeView.swift:216-231`).
  - **Source / Utility (ModuleGroupNodeView)** draws its own: padding 12, 8% + 3% (`ModuleGroupNodeView.swift:497-515`, `:833`).
  - **Vista** draws its own: padding 12, 8% + 3% (`VistaGraphNodeView.swift:259-275`).
  - **Inline utility nodes in `GraphDashboardView`** (Repeater, Delay, If/Else, Merge, Variable) have their own fills and selection rings. There are 18 literal `cornerRadius: 14` copies (for example `:7209-7213`, `:7497-7505`, `:8184-8192`, `:8261-8265`).
- **Result:** at the same zoom, Triggers and Sources look brighter and sit 2 pt tighter than Actions and Destinations, so the categories differ by more than their accent.
- **Fix:** one container and one token set for every node. Per-node code supplies only the header icon and accent. The mockup shows the target.

**U2. M13: expanding and collapsing a node ignores Reduce Motion.**
- **Where:**
  - `withAnimation(.easeInOut(duration: 0.18))` with no Reduce Motion check at `ConsoleGraphNodeView.swift:222`, `:237`, `:1234`, `:1249`, `:1321` and `:1335`, and at `ModuleGroupNodeView.swift:308`, `:703` and `:739`.
  - The chevron also adds a second `.animation` at `ModuleGroupNodeView.swift:712`.
  - Expanding changes the node's height, so every attached wire moves too.
- **Fix:** add one `graphDisclosureAnimation(reduceMotion:)` helper (nil under Reduce Motion) and use it everywhere.

**U3. U2: delete buttons on rows are too small, and they differ from each other.**
- **Where:**
  - `graphMinimumHitTarget` is 28 pt on macOS (`GraphNodeChrome.swift:325`). The rule's dense-desktop floor is 40 pt.
  - Many row delete buttons don't use it at all and are just the glyph, about 14–16 pt:
    - `ModuleGroupNodeView.swift:819-827` (custom people);
    - `:638-645` (rules);
    - `ConsoleGraphNodeView.swift:1916-1923` and `:2307`;
    - `TriggerGraphNodeView.swift:1113-1121` and `:1482`.
  - `ActionGraphNodeView.swift:1599-1607` does it right.
  - The destructive colour varies too: red for DiGiCo actions, grey everywhere else.
- **Fix:**
  - A shared `GraphRowDeleteButton` with a 28→40 pt target, hit slop that doesn't overlap neighbouring controls, a grey glyph and a red hover.
  - Raise `graphMinimumHitTarget` to 40 pt on macOS where the layout allows.

**U4. I6: delete buttons on rows have generic accessible names.**
- **Where:** "Remove" (`ModuleGroupNodeView.swift:827`), "Remove Rule" (`:645`), "Remove Action" (`ConsoleGraphNodeView.swift:1922`), "Clear shortcut".
- **Fix:** name the item, as `ActionGraphNodeView.swift:1606` already does ("Delete argument 2"). For example: "Remove Sam Lee", "Remove rule “amen”".

**U5. Work on the canvas's hot path re-renders too many nodes (swiftui-expert performance).**
- **(a) Focus registry.** `@StateObject private var focusRegistry = TriggerNodeFocusRegistry.shared` (`TriggerGraphNodeView.swift:112`) uses `@StateObject` for a singleton the view doesn't own. Every trigger node observes one shared dictionary, so a focus change in one node re-renders all of them.
  - **Fix:** use `@ObservedObject` at minimum. Better: pass each node only its own requested focus, or use `@FocusState`.
- **(b) Sennheiser settings.** `SennheiserWirelessTriggerSettings` observes the whole `SennheiserWirelessService` (`:2448`), whose `channelsByDevice` carries meter levels. The settings panel re-renders at meter rate.
  - **Fix:** observe a small per-channel snapshot.
- **(c) Role lookups.** `linkNodeRole(for:)` and `isTriggerNodeId` scan `moduleGroupNodeInstances` linearly (15 such scans) and compute a SHA-256 per module group per call (`GraphDashboardView.swift:9202-9210`, `:9383-9429`). They run for every node on every render, for link validation and the Connect-to lists.
  - **Fix:** build `[UUID: GraphLinkNodeRole]` and `[UUID: groupKey]` once per graph change.

**U6. T2: changing numbers without tabular digits.**
- **Where:**
  - Counter "n / N" (`ModuleGroupNodeView.swift:1437`);
  - Sequence "n of N" (`:1480`);
  - Trigger "Pressed: N • Last: …" (`TriggerGraphNodeView.swift:1043`);
  - Current Time "Current value" (`ModuleGroupNodeView.swift:1185-1196`).
- **Fix:** `.monospacedDigit()`.

### Low

- **U7. S1:** inner cards use radius 10 inside a 14 pt node with 14 pt padding (`GraphNodeStyleTokens`). Concentric would be 0.
  - **Fix:** either radius 16 with 10 padding (inner 6), or keep inner cards as separate surfaces and say so in the tokens. The mockup uses 16/10/6.
- **U8.** Output port labels use a fixed 9 pt (`GraphNodeChrome.swift:105`). They are hard to read and don't follow text size.
  - **Fix:** use `.caption2`, minimum 10 pt.
- **U9. Settings edits skip undo.**
  - The Utility node settings write straight to the graph (`set: { graph?.counterNodeConfigByNodeId[nodeKey] = $0 }`, `ModuleGroupNodeView.swift:1420` and the Toggle, Sequence, Latch and Current Time blocks). That skips `performGraphEdit` and undo.
  - It also uses the optional-chained write that the same file warns doesn't reliably propagate (`:310-313`).
- **U10. Two tap handlers on the People "Teams" header.** It is a `Button` inside a row that also has an `onTapGesture` doing the same toggle (`ModuleGroupNodeView.swift:701-742`).
  - **Fix:** one `Button` spanning the row.
- **U11. Add Node hides unavailable nodes** (`addableGroups.filter { $0.isEnabled }`).
  - Console, Shure, Sennheiser and Vista disappear when no device is set up, and Word Trigger never shows (`GraphDashboardView.swift:2568`). Users can't find them (U20/U24).
  - **Fix:** show these rows dimmed, with the reason and a "Set up in Settings" link. This is a product decision (J).
- **U12.** `GraphNodeChromeContainer` takes `AnyView` overlays (`GraphNodeChrome.swift:32-33`).
  - **Fix:** make them generic `@ViewBuilder` parameters.
- **U13.** `GraphDashboardView.swift` is 12,064 lines, with the Utility nodes and the console node factory written inline. Moving each node into its own view also fixes U1 and U14.
- **U14.** The port dot (10 pt circle, black 55% ring) is copied about 10 times (`GraphDashboardView.swift:7235`, `:7257`, `:7330`, `:7356`, `:7387`, `:7426`, `:7448`, `:7509`, `:8191`, `:8499`).
  - **Fix:** extract a `GraphPortNub`.
- **Kept on purpose, not flagged:**
  - The category accent borders (orange, green, blue, purple) are tinted, which S2 discourages. They carry meaning, so they stay.
  - The trigger pulse (1.03 scale, off under Reduce Motion) is fine.

---

## Fix groups to choose from

Each group can land on its own. The runtime groups (A–F) get tests first. The UI groups (G–H) have mockups in `side-session-notes/…/node-ui-mockups.html`. I will make no code changes until you've picked.

| Group | What | Findings | Size | Notes |
|---|---|---|---|---|
| **A. Branch-correct console actions** | Console actions follow only the output that fired | R1 | S | Runtime only; tests per branch type |
| **B. Shared automation reads its sources** | Execution context resolves values from the graph that's running | R2 | XS | One-line fix plus a test |
| **C. Save and duplicate integrity** | Save the People source mode; Duplicate Tab keeps links, positions and all node settings | R3, R4 | M | Round-trip tests; a guard test that covers every `…ByNodeId` |
| **D. Flow timing and state** | Branches run in parallel; stateful nodes read fresh state; Merge runs once per event | R5, R6, R13 | M | Needs decision J for Merge |
| **E. Payloads and sources** | Current Time works through links without the per-second writes; dB passes its level; console Send binding accepts Delay and other event nodes; Sequence clamp | R7, R8, R10, R14 | M | |
| **F. No silent drops** | Echo suppression keyed per event; Vista and Notify report results | R9, R12, R19 | S | |
| **G. One node chrome** | Shared container, tokens, port nub, row delete button; split the inline nodes out of `GraphDashboardView` | U1, U7, U12, U13, U14 | L | Coordinate with `claude/console-node-ui` |
| **H. Accessibility and motion pass** | Reduce Motion on disclosures, 40 pt targets, named delete buttons, tabular digits, port label size, one Teams toggle, undo on Utility settings | U2, U3, U4, U6, U8, U9, U10 | S | |
| **I. Canvas performance** | Role/key index, focus registry, Sennheiser snapshot, Mirror lookup, dead code | U5, R16, R17 | S–M | |
| **J. Your decisions** | (1) Should private tabs run when not selected? (R11) (2) Merge: once per event, or once per arrival? (R13) (3) Show unavailable nodes dimmed in Add Node? (U11) (4) Wireless/dB triggers: fire on change by default? (R15) | | — | Answers change D, E and G |

**Suggested order:** A, B and C first. They are small, each fixes something that silently does the wrong thing in a live service, and none touches UI. Then D and F, then H, then G (after the console-node branch merges).

## Found while fixing A–C (not fixed)

- `duplicatedModule` (`DashboardRootView.swift:8125`) leaves out `dawTransportConfig` and `rosterTeamAssignmentsConfig`, so duplicating a tile or tab resets DAW Transport and Roster Team Assignments modules.
