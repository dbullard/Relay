# Console control audit (2026-12-05)

This audit follows every audio console Relay can drive, from the automation graph and the
Send-All path down to the bytes each connector puts on the wire. It is based on `main` at
`168c727`. The first pass changed no code, and nothing in this work connected to a console.

**Update, same day:** with your OK I downloaded the official Allen & Heath, Yamaha and Avid documents
and checked every A&H, Yamaha and VENUE claim against them. The verdicts are in
[Verification against official documents](#verification-against-official-documents). The per-console
tables and the ranked problems below are updated to match: problems 22–26 are new, and
problems 2, 10, 12, 14 and 20 changed.

**Update 2 (code changes):** fix groups A, G and B are now done on this branch. See
[Fixes made](#fixes-made-groups-a-g-and-b) for what changed in each problem, what is still
open, and what still needs checking on hardware. The problem descriptions below are left as
they were found, with line numbers from `168c727`.

**Update 3 (second round):** groups C, D, F and I, the Send-All results, and the rest of the
Qu send tables are done too. See [Second round](#second-round-groups-c-d-f-and-i). Still
open: E (dLive TLS), H (Yamaha over RCP), and the low-severity problems 13, 17–19 and 21.

**Update 4 (third round):** E (dLive TLS, trust on first use), problems 13, 17, 18, 19 and 21,
and the WING checks are done or closed. Vista is now checked against Chroma-Q's own release notes,
and that check found a wrong address. See [Third round](#third-round-e-the-low-severity-problems-wing-and-vista).
H and the legacy Qu-16/24/32 were left as they are, by choice.

## How to read the protocol claims

Each claim names the document it was checked against, with one of these tags:

| Tag | Source | Official? |
|---|---|---|
| **[REPO]** | Evidence in Relay's own code, mostly the network scan merged in `b4daa05` | n/a |
| **[APPLE]** | Network.framework behaviour (`NWConnection`, `NWProtocolTLS`) | Official (Apple) |
| **[AH-dLive]** | Allen & Heath, *dLive MIDI Over TCP/IP Protocol* V1.9 (checked) | Official |
| **[AH-Avantis]** | Allen & Heath, *Avantis MIDI TCP/IP Protocol*, help-centre article for firmware V2.0+ (checked) | Official |
| **[AH-SQ]** | Allen & Heath, *SQ MIDI Protocol* Issue 5, firmware V1.5+ (checked) | Official |
| **[AH-Qu]** | Allen & Heath, *Qu MIDI Protocol* V1.9 for Qu-16/24/32 (checked) | Official |
| **[AH-Qu567]** | Allen & Heath, *Qu-5/6/7 MIDI Protocol* Issue 2, firmware V1.1+ (checked) | Official |
| **[YAM-DM]** | Yamaha, *DM Series OSC Specifications* V2.0.0 (checked) | Official |
| **[YAM-PM]** | Yamaha, *RIVAGE PM Series OSC Specifications* v1.02 (checked) | Official |
| **[X32-PGM]** | Patrick-Gilles Maillot, *Unofficial X32/M32 OSC Remote Protocol* | **Unofficial** |
| **[WING-COMP]** | `bitfocus/companion-module-behringer-wing` source: `src/actions/control.ts`, `src/commands/control.ts` and `src/models/*.ts` (read in the third round) | **Unofficial** |
| **[YAM-DM7]** | Yamaha, *DM7 Series OSC Specifications* v1.1.0 (cited in `YamahaConsoleService.swift`; superseded by [YAM-DM]) | Official |
| **[YAM-RCP]** | Yamaha RCP over TCP 49280; documented officially only for MCP1 and amplifiers; Companion's `yamaha-rcp` module covers CL/QL, RIVAGE and DM7 | Partly official |
| **[DIGICO]** | DiGiCo publishes no third-party OSC spec; the addresses come from the legacy Relay app, and DiGiCo is confirmed on hardware (it carries no PREVIEW badge) | **Unofficial** |
| **[AVID]** | Avid, "VENUE 8.2 adds OSC support to Avid VENUE S6L" (avid.com resource centre; checked). It describes the modes and trigger types but not the wire framing | Official |
| **[VISTA]** | Chroma-Q, *Vista 3 R5.0 Release Notes*, document revision 9 (last modified 03/02/2026), OSC tables on pages 38–43 (checked in the third round). The copy read is hosted by a distributor (sceneteknikk.no), but the document is Chroma-Q's | Official |
| **[VISTA-COMP]** | `bitfocus/companion-module-chromaq-vista` source, `src/actions.ts` and `src/core/client.ts` | **Unofficial** |
| **[OSC]** | OpenSoundControl 1.0/1.1 specifications (framing on stream transports) | Official |

"Memory" means I'm relying on my own knowledge of that document and it still needs checking.
"Code" means I confirmed it by reading Relay's source. X32, WING, DiGiCo and Vista were not checked
again: the first three have no official third-party spec. Vista was checked in the third round,
against [VISTA].

## Verification against official documents

These are the documents downloaded for this check, all from the manufacturers' own sites:

| File | Source | Size (bytes) |
|---|---|---|
| `dLive-MIDI-Over-TCP-Protocol-V1.9.pdf` | allen-heath.com | 126,025 |
| `SQ-MIDI-Protocol-Issue5.pdf` | allen-heath.com | 483,732 |
| `Qu_MIDI_Protocol_V1.9.pdf` | allen-heath.com | 150,602 |
| `Qu567_MIDI_Protocol_Iss2.pdf` | allen-heath.com | 652,765 |
| `DM_osc_specs_V200_en.pdf` | usa.yamaha.com, download id 2323647 | 702,717 |
| `RIVAGE_PM_osc_specs_v102_en.pdf` | usa.yamaha.com, download id 2089676 | 741,725 |
| Avantis MIDI TCP/IP Protocol (web article) | support.allen-heath.com | — |
| VENUE 8.2 OSC article (web page) | avid.com | — |

| Claim | Verdict | Source |
|---|---|---|
| SQ has no channel-name message, so SysEx names on SQ do nothing | **Confirmed.** The SQ protocol has no name message of any kind | [AH-SQ] |
| SQ's factory MIDI channel is 1 | **Not confirmed.** The SQ document gives no factory channel. It says only that control uses channel N and DAW strips use N+1. Relay's default of 12 has no support in it either, and the scan still drops the channel it finds | [AH-SQ] |
| A&H scene recall is `BN 00 bank`, `CN scene` | **Confirmed** for dLive, Avantis, SQ and Qu-5/6/7 | all A&H documents |
| SQ accepts scenes 1–500 | **Refuted.** SQ has 300 scenes, in banks 00–02, and blank scenes can't be recalled. Relay accepts up to 500 and would send bank 03 | [AH-SQ] |
| dLive and Avantis default to base channel 12 | **Avantis confirmed:** "The default is MIDI Channel 12 to 16". The dLive document gives the range 1–12 and uses channel 12 in its examples, but states no default | [AH-Avantis], [AH-dLive] |
| dLive Surface uses ports 51328 and 51329 | **Not documented.** The dLive document lists only 51325 (plain) and 51327 (TLS), reachable "via any Network port on the dLive Surface or MixRack". Relay's Surface ports have no official source | [AH-dLive] |
| dLive TLS login is `"%02X,password"` | **Partly confirmed.** The first data must be "UserProfile, UserPassword", with UserProfile 00–1F. The console replies `AuthOK` or drops the connection. The document doesn't say whether the profile is ASCII hex text or a raw byte, or whether a space follows the comma. Check on hardware | [AH-dLive] |
| The dLive Surface can't recall scenes (Relay skips it) | **No support in the document.** It makes no distinction between Surface and MixRack for any message | [AH-dLive] |
| Name length: 16 characters for dLive, 8 for Avantis | **Avantis 8: confirmed.** The dLive document states no limit | [AH-Avantis], [AH-dLive] |
| Avantis has inputs 1–64 | **Out of date.** V2.0 firmware has 96 inputs (CH 00–5F), and Relay rejects inputs 65–96 | [AH-Avantis] |
| The Qu action tables (SQ layout) are right for Qu-5/6/7 | **Confirmed.** These all match: the mute table (inputs 00–1F, ST1 20, ST2 22, USB 24, FX returns 3C+, LR 44, mixes 45+, DCA MSB 02, mute groups MSB 04), the input→LR, input→aux (base 44 + 12 per input) and input→FX-send (MSB 4C, base 14) levels, ST/USB/group/FX-return to LR, the LR master (`4F 00`) and the mix masters (`4F 01–0C`) | [AH-Qu567] |
| Qu/SQ pan | **New bug (problem 22).** Pan uses the *level* parameter numbers, so a pan action moves the fader. Pan has its own table, starting at MSB `50` (input 1 → LR is `50 00`) | [AH-Qu567], [AH-SQ] |
| Qu "mix → LR" level | **New bug (problem 23).** `(40, 45+n)` is input 1 → aux n+1 in the table; no mix-to-LR send exists | [AH-Qu567] |
| The Qu tables are wrong for Qu-16/24/32 | **Confirmed.** Legacy Qu uses Note On for mutes, NRPN MSB = channel (inputs 20–3F, LR 67), LSB 17 for faders and LSB 16 for pan. Scene recall uses bank 1 only, scenes 1–100 | [AH-Qu] |
| Qu/SQ level values | Values depend on the console's NRPN Fader Law setting (audio or linear taper). Any future dB conversion has to know which one is set | [AH-Qu567], [AH-SQ] |
| Soft keys are `9N 30+k 7F`, `8N 30+k 00` | **Confirmed** for Qu-5/6/7 (16 keys) and SQ | [AH-Qu567], [AH-SQ] |
| Yamaha DM: port and addressing | **Confirmed:** UDP 49900, with one index for channel parameters (`/InCh/Fader/On/1 1`); Y appears only on sends. The first draft's "two 0-based indices" came from RCP and doesn't apply to DM OSC | [YAM-DM] |
| Yamaha DM: every value sent as a string | **Not settled.** The spec says the value is "integer or string" and shows numbers without quotes, but it never names type tags. The RIVAGE spec types the same parameters as `i:` int, so int32 is the safer reading | [YAM-DM], [YAM-PM] |
| DM scene recall | **Confirmed:** `/yosc:req/ssrecallt_ex scene_a "4.00"`, scenes 1.00–499.99, `scene_b` for list B | [YAM-DM] |
| RIVAGE PM over the same OSC as DM7 | **Refuted in three ways (problem 24).** (a) Every address takes `/X/Y`, with Y = 1 for channel parameters (`/InCh/Fader/Level/1/1 -32768`); Relay sends X only. (b) Level, on and pan are typed `i:` int; Relay sends strings. (c) Scene recall is `/yosc:req/ssrecallt_ex MIXER:Lib/Scene "5.00"` (1.00–999.99), but Relay sends `scene_a`. The code comment at `YamahaConsoleService.swift:316-318` claims the opposite and cites the DM7 document. Port 49900 and the 8-character name limit are confirmed | [YAM-PM] |
| VENUE framing | **Still broken, now with an official basis.** VENUE lets you choose OSC 1.1 or "1.0/Auto". Unframed OSC on TCP is wrong under both, since 1.0 needs a length prefix and 1.1 needs SLIP. Avid's page doesn't give the bytes, so check on hardware | [AVID], [OSC] |
| VENUE connection modes | **New (problem 25).** The modes are TCP Client (the S6L connects out), TCP Server (the S6L listens) and UDP, which works over ECx only. Relay's "TCP Client" setting means the S6L must be set to *TCP Server*. Relay's "UDP" reaches an S6L only from a Mac on the ECx network | [AVID] |
| VENUE level and pan floats | **New (problem 26).** VENUE triggers are "OSC Message Received", "OSC Integer" (>, <, =) and "OSC Boolean". There is no float trigger, so a float level or pan can only fire "message received", and its value is ignored | [AVID] |

## How commands reach a console

There are exactly four live producers of `ConsoleCommand` (`Dashboard/Automation/GraphCommands.swift:29`):

| Producer | Shown when | Emits | Code |
|---|---|---|---|
| People → console assignments (Send All, the node's Send button, or a trigger binding) | A People node is linked to the console node | `setChannelName` | `GraphActionExecutor.swift:1022-1044` |
| PCO rundown → console snapshots (the same three entry points) | A PCO rundown is linked | DiGiCo: `createSnapshot` + `renameSnapshot`. X32/M32: `createCue` or `createSnippet`. Every other console: `renameSnapshot` | `GraphActionExecutor.swift:838-911` |
| Standard Console Actions (trigger-linked) | The console has `channelMute`, `channelLevel` or `channelPan` = supported | `fireSnapshot`, or `setChannelParameter` for mute, level and pan; VENUE gets `venueOSC` | `GraphAutomationRuntime.swift:2620-2710`, `GraphDashboardView.swift:8133`, `:8635` |
| Qu actions (trigger-linked) | The model is `AH_Qu*` | `sendMidi` with raw bytes | `GraphAutomationRuntime.swift:2626-2633`, `:2712-2932` |
| DiGiCo actions (trigger-linked) | The model is `DiGiCo` | `digicoOSC` / `digicoOSCInt32` | `GraphAutomationRuntime.swift:2635-2649` |

`GraphRuntime.evaluate` and `evaluateTriggerEvent` (`GraphRuntime.swift:267`, `:309`) also build
console commands, but **nothing calls them**; they are dead code. No dashboard module in
`Dashboard/Modules/` sends console commands directly. Vista is driven separately, from its own node
(`VistaIntegration.swift:266`).

Everything goes through `ConsoleConnectorRegistry.execute` (`ConsoleConnector.swift:152`). It groups
commands by device and **awaits each device's connector in turn**.

## Capabilities vs. what really works

| Console | Capability (`ExternalDevices.swift:596-680`) | What actually works end to end | Mismatch |
|---|---|---|---|
| DiGiCo | names ✓, scene recall ✗, scene store ✓, MIDI transport | names, snapshot create and rename, mute/solo/fader/macro through DiGiCo actions | `.midi` listed but no MIDI path; mute/fader exist but are reported unsupported (separate UI, harmless) |
| X32 / M32 | names, scene recall, scene store, mute/level/pan ✓ | All of it; "scene store" really means cues and snippets | Scene recall silently no-ops with the default `"1.00"` scene number |
| dLive | names ✓, scene recall ✓ | **Names only.** Nothing in the UI can emit `fireSnapshot` for dLive | Scene recall is advertised but unreachable. Surface target drops recall silently. TLS likely never connects |
| Avantis | names ✓, scene recall ✓ | **Names only** | Scene recall is unreachable |
| SQ | names ✓, scene recall ✓ | **Nothing reliable.** Names use dLive SysEx, which SQ doesn't answer; recall is unreachable and defaults to the wrong MIDI channel | Both advertised capabilities are wrong today |
| Qu | names ✗, scene recall ✓ | Scene recall, soft keys, mute and levels through Qu actions (raw NRPN) | The tables follow the SQ layout (see Qu) |
| DM7 / RIVAGE | names, scene recall, mute/level/pan ✓ | DM7: all wired, addressing confirmed, string typing unconfirmed. **RIVAGE: every command malformed** (problem 24) | See Yamaha |
| CL / QL | scene recall ✓ (MIDI) | **Nothing.** Recall is unreachable from the UI, and would need a manual MIDI program-change map | Scene recall is advertised but unreachable |
| WING | scene recall, mute/level/pan ✓ | All are wired | Scene recall silently no-ops with the default `"1.00"` |
| VENUE S6L | scene recall, mute/level/pan ✓ (templates) | UDP mode only; **TCP mode, the default, sends unframed OSC** | See VENUE |

---

## Per-console tables

### DiGiCo (confirmed on hardware)

Transport: OSC over UDP to `device.port`, using `OSCClient` (`ConsoleConnector.swift:289`). No
handshake.

**Sources (checked 2026-12-05):** DiGiCo still publishes no command reference for OSC the console
*receives*. Its only official OSC page covers "Generic OSC", where the console *sends* user-defined
messages to other devices. Relay's addresses come from the DiGiCo iPad app's protocol (Setup →
External Control → DiGiCo iPad), which is undocumented and could change with a firmware update. The
most complete community list (StageHacks) covers input-channel parameters only. It gives `mute` as a
float `0.0`/`1.0`, matching Relay, and says the console replies to every message whose value changed
or was invalid. Relay never listens for those replies.

| Command | Path | Sends | Protocol says | Verdict |
|---|---|---|---|---|
| Channel name | Assignments → `setChannelName` → `ConsoleConnector.swift:503-506` | `/Input_Channels/{max(1,n)}/Channel_Input/name ,s` (`"` becomes `'`, no length cap) | [DIGICO] the same address the legacy app used | OK (hardware-confirmed) |
| Snapshot create | Rundown → `createSnapshot` → `:508-511`, `:2333-2336` | `/Snapshots/New_Snapshot/{idx} ,i 0`, then 120 ms | [DIGICO] legacy | OK, apart from the index offset edge case (problem 15) |
| Snapshot rename | Rundown → `renameSnapshot` → `:513-516`, `:2340-2344` | `/Snapshots/Rename_Snapshot/{idx} ,s name` | [DIGICO] legacy | OK |
| `fireSnapshot` | None live (Standard actions are hidden for DiGiCo) | Parses `"12:Name"` and does create + rename; **never a recall** | — | Misnamed, but unreachable |
| Mute / solo | DiGiCo actions → `digicoOSC` → `:538-539` | `{/Input_Channels\|/Control_Groups\|/Group_Outputs\|/Aux_Outputs\|/Matrix_Outputs}/{n}/mute ,f 1.0/0.0` (same for `solo`) | [DIGICO] community templates use these paths. The StageHacks list gives input `mute` as a float `0.0`/`1.0` (unofficial). Output, control-group and `solo` paths aren't in it | Input mute plausible; the rest is unverified |
| Fader | as above | `…/{n}/fader ,f <dB>` | [DIGICO] the fader takes dB | Plausible |
| Macro | DiGiCo actions → `digicoOSCInt32` → `:541-542` | `/Macros/Recall_Macro/{n} ,i n` (`max(0,n)`, so 0 is allowed) | [DIGICO] unverified | Verify |
| Scene recall | — | — | A forum post gives `/Snapshots/Recall_Snapshot/{n}` (unofficial, unverified) | Feature gap; the capability correctly says unsupported. Check that address on hardware before adding recall |

### Behringer X32 / Midas M32 (confirmed on hardware)

Transport: OSC over UDP to `host:10023`, bound to local port 10024 with an ephemeral fallback
(`ConsoleConnector.swift:606-780`). Each batch opens with `/xremote`, sends it again every 10
commands, and spaces commands 35 ms apart.

| Command | Path | Sends | Protocol says ([X32-PGM], unofficial) | Verdict |
|---|---|---|---|---|
| Channel name | Assignments → `:867-872` | `/ch/NN/config/name ,s` (12 chars) | Same: 12-character name | OK. Assignments skip channels above 32 (`GraphActionExecutor.swift:1865`) |
| Scene recall | Standard action → `fireSnapshot` → `:1126-1139`, `:932-935` | `/load ,si "scene" n` with n clamped to 0…99 | `/load ,si scene 0–99`; the console numbers scenes 00–99 | Wire format OK. **The default scene `"1.00"` fails `Int()` and is silently dropped** (problem 8) |
| Mute | Standard action → `:875-879` | `/ch/NN/mix/on ,i 0\|1` (1 = on, meaning unmuted) | Same | OK |
| Level | Standard action → `:881-885`, `:637-651` | `/ch/NN/mix/fader ,f` using the four-segment curve | Same curve (f≥0.5: dB=40f−30; f≥0.25: 80f−50; f≥0.0625: 160f−70; else 480f−90) | OK (unit-tested, `RelayTests.swift:240-262`) |
| Pan | Standard action → `:887-891` | `/ch/NN/mix/pan ,f 0…1` | Same | OK |
| Cue create | Rundown → `createCue` → `:908-911` | `/add ,sis "cue" (101+idx) name` | Cue numbers are encoded as 100·major + 10·minor + sub (1.0.1 = 101) | Probably OK; verify `/add` against [X32-PGM] |
| Snippet create | Rundown → `createSnippet` → `:920-923` | `/add ,sis "snippet" idx name` | Same `/add` form | Verify |
| Snippet rename | No live producer | `/-show/showfile/snippet/NNN/name ,s` | Same | OK, but unused |
| Any channel above 32 | Standard actions | **Clamped to 32**: channel 40 → `/ch/32/…` | Aux ins are `/auxin/01-08` | **Bug** (problem 9) |

### Allen & Heath dLive (MixRack / Surface) — preview

Transport: MIDI over TCP. MixRack uses 51325, or 51327 with TLS; Surface uses 51328, or 51329 with
TLS (`ConsoleConnector.swift:1275-1286`). The connection stays open between batches. [AH-dLive] documents
only 51325 and 51327, on any network port of either the Surface or the MixRack; nothing documents 51328/51329.

| Command | Path | Sends | Protocol says ([AH-dLive], checked) | Verdict |
|---|---|---|---|---|
| Channel name | Assignments → `:1605-1617` | `F0 00 00 1A 50 10 01 00 0N 03 CH <name≤16> F7`, where CH = input−1 (0…127) | Same header and message; inputs 1–128 on base channel N | Format OK. The document states no name length (the code allows 16) |
| Name read (sync) | Settings or dashboard resync → `:1359-1381` | `… 0N 01 CH F7`, expecting the reply `… 0N 02 CH name F7` | Same | OK |
| Scene recall | **No live producer** (Standard actions are hidden, `GraphDashboardView.swift:8635`) | It would send `BN 00 bank`, `CN prog`, where bank = (s−1)/128 and prog = (s−1)%128, for scenes 1…500 | Same, scenes 1–500 in banks 00–03 | Unreachable (problem 3). **Surface target: silently skipped** (`:1817-1819`, problem 14), with no support in the document |
| Base MIDI channel | `consoleBaseMidiChannel ?? 0x0B` (`:1235`, `:1702`) | Channel 12 | Range 1–12; the examples use 12; no stated default | OK as a default |
| TLS | `NWProtocolTLS.Options()` with default validation (`:1309-1312`); sends `"%02X,password"` (`:1401`) and waits for `AuthOK` | — | The console's certificate is not one the system trusts for an IP address [APPLE]. [AH-dLive]: the first data is "UserProfile, UserPassword" (profile 00–1F), and the reply is `AuthOK` | **Very likely fails the handshake** (problem 5). The document doesn't say whether the profile is hex text or a byte |
| Mute / level / pan | None | — | Available over NRPN | Not implemented; the capability correctly says unsupported |

### Allen & Heath Avantis — preview

Identical to dLive, with 64 inputs (CH 0…63) and names capped at 8 characters (`:1590-1595`,
`:1608-1609`). [AH-Avantis] confirms the header, the 8-character names, port 51325, base channel 12
as the default, and recall of scenes 1–500. V2.0 firmware has **96 inputs** (CH 00–5F), so Relay
wrongly rejects 65–96 (problem 20). Port 51325, no TLS. The scan identifies an Avantis by its answer to the dLive SysEx
name request [REPO], which supports using the shared header. Scene recall is **unreachable**, as for
dLive.

### Allen & Heath SQ — preview

Transport: the same `AllenHeathConsoleConnector` and dLive SysEx (`ConsoleConnector.swift:123-124`,
`:1763-1764`).

| Command | Path | Sends | Protocol says | Verdict |
|---|---|---|---|---|
| Channel name | Assignments → `:1596-1616` | dLive SysEx `… 0N 03 CH name F7` | [AH-SQ] (checked): SQ's MIDI protocol is NRPN-based and has no channel-name message. [REPO]: the scan can only identify an SQ by an NRPN get reply, because SQ never answers the dLive SysEx name probe (`ExternalDeviceDiscovery.swift:1384-1398`) | **Wrong protocol**: names are silently ignored (problem 2) |
| Scene recall | **No live producer** | `BN 00 bank`, `CN prog` on channel 0x0B | [AH-SQ]: the same Bank and Program form, but only **300 scenes** (banks 00–02). The document gives no factory channel | Unreachable. Relay allows scenes up to 500, and the channel defaults to 12 instead of what the scan found (problem 2) |
| Base MIDI channel | Scan: never saved. Editor stepper defaults to 12 (`ExternalDevicesSettingsView.swift:3916`) | Channel 12 | [AH-SQ] states no factory default; control uses channel N, DAW uses N+1 | **Known issue, confirmed.** The scan already knows the channel (`status & 0x0F`, `ExternalDeviceDiscovery.swift:1432`) but `classify` drops it (`:1394-1396`) |
| Mute / level / pan / soft keys | Not offered for SQ | — | [AH-SQ]: NRPN tables, which are **already implemented**, labelled as Qu (`GraphAutomationRuntime.swift:2788-2932`). The mute and level numbers match; pan does not (problem 22) | Gap: the SQ console can't use the SQ code that exists |

How big the known channel issue is: a scanned SQ always gets channel 12. Until someone changes the
stepper to the console's channel or sets the console to channel 12, every SQ recall would go out on the wrong channel, if
recall were reachable at all. For a scanned dLive or Avantis it only matters when the console isn't on
its factory channel 12. The dLive/Avantis probe only tries base channels 1–12
(`ExternalDeviceDiscovery.swift:1348`, `:1371`), which matches the N…N+4 channel block those consoles
use.

### Allen & Heath Qu — preview

Transport: MIDI over TCP to `device.port` (the scan saves 51325). It connects once per batch and
disconnects afterwards (`ConsoleConnector.swift:1932-1977`). The channel is
`consoleBaseMidiChannel ?? 0`, which is channel 1.

| Command | Path | Sends | Protocol says ([AH-Qu567] and [AH-Qu], checked) | Verdict |
|---|---|---|---|---|
| Scene recall | Qu action → `sendMidi` (`GraphAutomationRuntime.swift:2715-2731`) | `BN 00 (bank−1)`, `CN (prog−1)` | Qu-5/6/7: banks 00–02, 300 scenes. Qu-16/24/32: bank 1 only (`BN 00 00 BN 20 00`), scenes 1–100 | OK. "Next" and "Previous" are fixed offsets from the configured program, not relative to the current scene |
| Soft key | Qu action (`:2733-2737`) | `9N 30+k 7F`, `8N 30+k 00` | Confirmed for Qu-5/6/7 (16 keys) and SQ | OK |
| Mute / group mute | Qu action (`:2739-2748`, `:2834-2858`) | NRPN `BN 63 MSB`, `62 LSB`, `06 00`, `26 00\|01`; toggle is `BN 60 00` | **These are SQ's NRPN tables** (inputs 00–1F, ST1 0x20, LR 0x44, Aux 0x45…, DCA MSB 02, mute groups MSB 04). Qu-16/24/32 address channels differently (inputs from 0x20, LR 0x67), with mute as Note On and the fader as NRPN with MSB = channel | **Confirmed correct for Qu-5/6/7.** **Wrong for Qu-16/24/32** (problem 12) |
| Levels / pan | Qu action (`:2754-2757`, `:2859-2932`) | NRPN with a raw 14-bit value the user types | Qu-5/6/7 level tables match. Pan has its own table (MSB `50`+), and values follow the console's NRPN Fader Law | Levels OK for Qu-5/6/7. **Pan moves the fader** (problem 22). **Mix → LR level hits input 1's aux send** (problem 23). There's no dB conversion |
| `fireSnapshot` / names | Connector `:1948-1955` | — | — | Recall exists in the connector but has no producer. Names are unsupported, matching the capability |

### Yamaha DM7 / RIVAGE PM — debug-only builds, preview

Transport: OSC over UDP to `device.port`, which the scan sets to 49900 (`YamahaDiscoveryService.swift:40-42`).
There's no handshake. The service is shared with the Settings screen through
`YamahaConsoleServiceRegistry`.

| Command | Path | Sends | Protocol says | Verdict |
|---|---|---|---|---|
| Channel name | Assignments → `YamahaConsoleService.swift:96-102`, `:162-173` (200 ms debounce) | `/yosc:req/set/MIXER:Current/InCh/Label/Name/{ch} ,s <8 chars>` | [YAM-DM]: the same address with one index. [YAM-PM]: `/Name/{ch}/1`, string, at most 8 characters | DM: OK. RIVAGE: missing `/1` (problem 24). A name already sent is never sent again, even if someone changed it on the console (`:168`) |
| Scene recall | Standard action → `:123-129` | `/yosc:req/ssrecallt_ex ,ss "scene_a" "1.00"` | [YAM-DM]: `ssrecallt_ex scene_a "4.00"`, 1.00–499.99. [YAM-PM]: `ssrecallt_ex MIXER:Lib/Scene "5.00"`, 1.00–999.99 | DM: OK. **RIVAGE: wrong**. Relay sends `scene_a`, and the editor shows the bank picker only for DM7 (`ExternalDevicesSettingsView.swift:4031`) (problem 24) |
| Mute | Standard action → `:106-109` | `…/InCh/Fader/On/{ch} ,s "0"\|"1"` | [YAM-DM]: one 1-based index, value "integer or string". [YAM-PM]: `/On/{ch}/1`, typed `i:` int | DM: addressing OK, string typing unconfirmed (problem 10). **RIVAGE: wrong address and type** (problem 24) |
| Level | Standard action → `:111-115` | `…/Fader/Level/{ch} ,s "-1000"` (dB×100, with −32768 for −inf) | [YAM-DM] and [YAM-PM]: −32768…1000, scaling 100 (dB×100) | Scaling OK. Typing as for mute |
| Pan | Standard action → `:117-121` | `…/ToSt/Pan/{ch} ,s "-63…63"` | [YAM-DM] and [YAM-PM]: −63…63 | Range OK. Typing as for mute |
| RIVAGE over OSC at all | — | — | [YAM-PM]: RIVAGE does have OSC on UDP 49900, but every address takes `/X/Y`, numeric values are `i:` int, and scene recall uses `MIXER:Lib/Scene` | **Every RIVAGE command is malformed** (problem 24) |

### Yamaha CL / QL — debug-only builds, preview

| Command | Path | Sends | Protocol says | Verdict |
|---|---|---|---|---|
| Scene recall | **No live producer** (no mute capability, so Standard actions are hidden; test `RelayTests.swift:108` locks this in) | It would send a MIDI Program Change through CoreMIDI to `yamahaMidiOutputDestinationID`, using a **hand-made** program→scene map (`YamahaConsoleService.swift:130-137`, `:278-288`). Without a mapping it does nothing, quietly | CL/QL do receive Program Change for scene recall. They also accept RCP on TCP 49280 (`ssrecall_ex MIXER:Lib/Scene n`, names, faders) [YAM-RCP], and the scan already talks RCP to them | **Known issue, confirmed and worse**: the saved IP is unused, and even the MIDI path can't be reached (problems 3 and 11) |
| Names, mute, level, pan | Skipped for `.clql` (`ConsoleConnector.swift:2147`, `:2155`) | — | All available over RCP | Capability correctly says unsupported |

### Behringer WING — preview

Transport: OSC over UDP to `host:2223`, always; `device.port` is ignored (`WingConsoleService.swift:22`, `:92`).

| Command | Path | Sends | Protocol says ([WING-COMP], unofficial) | Verdict |
|---|---|---|---|---|
| Mute | Standard action → `:42-45` | `/ch/{n}/mute ,i 1\|0` | Same | OK. No upper bound on channels (WING has 40) |
| Level | `:48-52` | `/ch/{n}/fdr ,f dB` (−144…10) | Same: dB float | OK |
| Pan | `:55-59` | `/ch/{n}/pan ,i −100…100` | Pan −100…100 | OK if the console accepts an int (Maillot documents a float) |
| Scene recall | `:62-66` | `/$ctl/lib/$actionidx ,i n`, then `/$ctl/lib/$action ,s "GO"` | Same sequence | Third round: [WING-COMP] takes a scene number from 1 to 16384 for `$actionidx` (0 keeps the current selection), so 1-based. Relay now rejects numbers outside 1–16384. Whether folders count is still unchecked. **The default `"1.00"` is silently dropped** (problem 8, fixed in the second round) |
| Channel name | — | — | WING has `/ch/{n}/name` | Gap; the capability correctly says unsupported |

### Avid VENUE S6L — preview

Transport: TCP client (the default) or UDP, to `device.port`, sending OSC built from operator address
templates (`VenueConsoleService.swift`).

| Command | Path | Sends | Protocol says | Verdict |
|---|---|---|---|---|
| Any action, TCP mode | `venueOSC` → `:49-67` | **A raw OSC packet written straight onto the TCP stream** (`OSCCodec.encode`, `OSCManager.swift:973`) | [OSC]: stream transports need framing, either a 4-byte length prefix (OSC 1.0) or SLIP (OSC 1.1). [AVID]: the S6L offers "1.1" or "1.0/Auto" | **Broken in the default mode under either version** (problem 4) |
| Scene recall | Template `{scene}` with `,T` | `T` type tag, no payload | [AVID]: "OSC Message Received" fires on any value | Plausible |
| Mute | Template `{channel}` with `,T` or `,F`; toggle is dropped | — | [AVID]: "OSC Boolean" triggers exist | Plausible |
| Level / pan | `,f dB` and `,f −1…1` | — | [AVID]: no float trigger, only Message Received, Integer (>, <, =) and Boolean | **The value is meaningless to VENUE** (problem 26) |

### Vista (lighting console kind) — preview

Transport: OSC over UDP through `OSCManager` to `device.port` (`VistaIntegration.swift:266-305`).
It sends `/V3/console/EX/{n}/spbPlay|spbPlayBack|spbSkipForward|spbSkipBack`, `T` and then `F`
after 120 ms; `gmFader` gets `,f 0…1`. Nothing else in this audit touches Vista.

Checked in the third round against [VISTA], with [VISTA-COMP] as a second opinion:

| Command | Relay sent | [VISTA] says | Verdict |
|---|---|---|---|
| Play | `/V3/console/EX/{n}/spbPlay` | Item 31, same address | OK |
| Back | `/V3/console/EX/{n}/spbPlayBack` | Item 32, **`spbPauseBack`**; there is no `spbPlayBack` | **Wrong address; fixed** |
| Skip forward / back | `spbSkipForward`, `spbSkipBack` | Items 34 and 33, same | OK |
| Grand master | `gmFader ,f 0…1` | Item 22 gives the address without a value; the other faders take 0–1 | Address OK; [VISTA-COMP] also sends 0–1 |
| Button value | `T`, then `F` 120 ms later | `1` on press, `0` on release; the type isn't stated | **Unverified.** [VISTA-COMP] sends the strings `"true"`/`"false"`, 20 ms apart, so Vista seems to accept more than one type. Check `T`/`F` on hardware |
| Target | `EX/1` by default | `EX/{n}`, numbered in the order the virtual EXs were added to the show file | OK |

---

## Connection lifecycle

| Connector | Transport | Timeout on connect | Before ready | After a drop | Keep-alive |
|---|---|---|---|---|---|
| DiGiCo `OSCClient` | UDP | n/a | Queued, flushed on ready | Rebuilt on the next send; **a failed send is re-queued at the front** and replayed later (`ConsoleConnector.swift:400-408`, problem 27) | None needed |
| X32 `X32OSCClient` | UDP | Waits up to 1 s | Queued, then paced 10 ms apart | `.failed` clears the connection; rebuilt on the next configure | `/xremote` per batch (only needed for receiving) |
| A&H `AllenHeathTCPService` | TCP (+TLS) | **None** | — | Reconnects if the state isn't `.ready` | None |
| Qu `QuMidiTCPService` | TCP | **None** | — | New connection per batch | n/a |
| Yamaha / WING / VENUE-UDP | UDP | n/a | `NWConnection` buffers | `.failed` drops the connection; rebuilt on the next send | None |
| VENUE-TCP | TCP | **None** | `NWConnection` buffers sends until ready | Same | None |

The three TCP connectors only finish connecting on `.ready` or `.failed`. When a TCP host refuses
the connection, is unreachable or is switched off, `NWConnection` goes to **`.waiting` and retries
for ever**; it doesn't fail [APPLE]. The scan already learned this: `b4daa05` says "Treat a refused
port (.waiting) as a fast failure". The connectors didn't get the same fix.

## Saved settings vs. what connectors read

| Setting | Written by scan | Written by editor | Read by connector |
|---|---|---|---|
| `port` | A&H 51325 or 51328, Qu 51325, X32 10023, WING 2223, DM7/RIVAGE 49900, CL/QL 49280 | Yes (A&H port follows target and TLS, `ExternalDevicesSettingsView.swift:3841-3850`) | DiGiCo, Qu, Yamaha OSC and VENUE use it. X32 (fixed 10023), WING (fixed 2223) and A&H (derived from submodel and TLS) ignore it, which is consistent |
| `consoleSubmodelIdentifier` | `dlive_surface` when found on 51328, otherwise nil (`ExternalDeviceDiscovery.swift:1810-1828`) | `dlive_mixrack`, `dlive_surface`, `avantis`, `sq`, `qu` | A&H only, to pick Surface; Avantis and SQ come from the model ID. **Known issue, confirmed and harmless** |
| `consoleBaseMidiChannel` | **Never** | A&H stepper (shows 12 when nil), Qu stepper (shows 1 when nil) | A&H uses `?? 0x0B`; Qu uses `?? 0`, and it also **overrides each action's own channel** (`GraphAutomationRuntime.swift:2761-2766`) |
| `yamahaDm7SceneBank` | No | Picker shown for DM7 only | Used for DM7 **and RIVAGE**. RIVAGE needs `MIXER:Lib/Scene` here, not `scene_a`/`scene_b` [YAM-PM] (problem 24) |
| TLS profile and password | No | dLive only | A&H |
| Yamaha program-change map and MIDI destination | No | Yes | CL/QL recall |
| VENUE templates and transport | No | Yes | VENUE |
| `consoleListenPort` (X32) | No | Set to 8000 | Unused; replies come back to the sending socket, so this is harmless |

---

## Problems, ranked

Severity: **High** means a command misfires, fires at the wrong time, or an advertised feature can't
work. **Medium** means a silent failure or a wrong default. **Low** means an edge case or cleanup.

Problems 22–27 came from the second pass (the document check, and a second look at DiGiCo) and are numbered last so the earlier numbers
stay stable. **22 (Qu/SQ pan moves the fader) and 24 (RIVAGE commands malformed) are High.**

1. **High: a TCP connect to an offline console hangs and can fire stale commands later.**
   - **Where:** `AllenHeathTCPService.connect()` (`ConsoleConnector.swift:1298-1347`) and `QuMidiTCPService.connectInternal()` (`:2050-2081`). Neither has a timeout, and both ignore `.waiting`.
   - **Effect:** the batch never returns. Because the registry awaits devices one at a time (`:180-214`), every later console in the same batch is blocked too, and the node never reports a failure.
   - **Stale fire:** if the console comes back hours later, the parked connection turns `.ready`, the continuation resumes, and the old commands go out, for example a scene recall.
   - **Repeats make it worse:** a second A&H execute builds a new connection and orphans the old one without cancelling it. Qu calls join the same hung `connectTask` (`:2036-2047`), so they all release together.
   - **VENUE TCP:** `NWConnection` buffers sends until ready, so the same late delivery happens there.
   - **Source:** [APPLE]; the scan's fix in `b4daa05`.

2. **High: SQ is driven with the dLive protocol, on the wrong default channel.**
   - **Names:** they go out as dLive SysEx (`ConsoleConnector.swift:1596-1616`), but SQ has no name message at all. [REPO] backs this up: SQ is identified only by NRPN (`ExternalDeviceDiscovery.swift:1384-1398`). Source: [AH-SQ], confirmed.
   - **Channel:** the default is 12 (`:1235`). [AH-SQ] states no factory channel, so the first draft's "SQ ships on channel 1" is unconfirmed. Either way, the scan has the real channel and drops it (`ExternalDeviceDiscovery.swift:1394`, `:1432`), so saving it is the fix.
   - **Scene range:** SQ has 300 scenes in banks 00–02 [AH-SQ], but `buildSceneRecallMessages` accepts 1…500 for every A&H model (`ConsoleConnector.swift:1644-1662`).
   - **Capabilities:** `ExternalDevices.swift:626-632` advertises names and recall for SQ.
   - **Fix options:**
     - Route SQ to an NRPN connector, reusing the SQ tables that currently sit in the Qu builder.
     - Save the scanned channel.
     - Mark SQ names unsupported.
     - Cap SQ recall at 300.

3. **High: scene recall is advertised but unreachable for dLive, Avantis, SQ and CL/QL.**
   - **Why:** `fireSnapshot` is only produced by Standard Console Actions (`GraphAutomationRuntime.swift:2694-2697`). Those are shown and run only for consoles with mute, level or pan support (`GraphDashboardView.swift:8133`, `:8635-8639`; `GraphAutomationRuntime.swift:2620-2624`).
   - **Effect:** A&H `recallScene` and the Yamaha CL/QL program-change path are dead code from the UI's point of view.
   - **Test:** `RelayTests.swift:108` locks the gate in.
   - **Source:** [REPO].

4. **High: VENUE in TCP mode, the default, sends unframed OSC.**
   - **Where:** `VenueConsoleService.swift:63-67` and `:84` write `OSCCodec.encode` output straight to a TCP stream.
   - **Why it fails:** OSC over a stream needs a length prefix (OSC 1.0) or SLIP (OSC 1.1).
   - **Source:** [OSC]. [AVID] confirms the S6L offers OSC "1.1" or "1.0/Auto", and unframed packets are wrong under both. Avid's page doesn't give the bytes, so the framing choice (SLIP for 1.1, length prefix for 1.0) needs a hardware check.

5. **High (dLive TLS only): the TLS handshake will almost certainly fail.**
   - **Where:** `NWProtocolTLS.Options()` with default certificate validation, connecting by IP address (`ConsoleConnector.swift:1309-1312`).
   - **Why:** the console's certificate won't chain to a trusted root for that IP, and there's no `sec_protocol_options_set_verify_block`.
   - **Also check:** [AH-dLive] says the first data is "UserProfile, UserPassword" with a profile of 00–1F, answered by `AuthOK`. It doesn't say whether the profile is hex text, as Relay's `"%02X,password"` (`:1401`) assumes, or a raw byte.
   - **Surface ports:** [AH-dLive] lists only 51325 and 51327, on any network port of the Surface or MixRack. Relay's Surface ports 51328/51329 (`:1275-1286`) aren't documented. The scan does treat a listener on 51328 as a Surface (`ExternalDeviceDiscovery.swift:1810-1828`), so check them on hardware before changing anything.
   - **Source:** [APPLE]; [AH-dLive].

6. **Medium: changing a device's model keeps the old connector.** `ConsoleConnectorRegistry.connector(for:)` caches by device ID and never checks the model again (`ConsoleConnector.swift:93-149`). Switch a device from dLive to DM7 and it keeps sending A&H SysEx until Relay restarts. Source: [REPO].

7. **Medium: "Succeeded" is reported whether or not anything was sent.**
   - **Where:** connectors return `Void`, and the runtime posts success right after `execute` (`GraphAutomationRuntime.swift:2432`, `:2464`, `:2566`, and the Test buttons).
   - **Silent drops include:**
     - a non-numeric scene number (X32 `:1135-1137`, WING `:2247-2249`);
     - an A&H connect failure (`:1787-1791`);
     - a dLive Surface recall (`:1817`);
     - a CL/QL scene with no mapping;
     - a mute set to "Toggle" for Standard actions (`:2700`).

8. **Medium: the default scene number `"1.00"` is silently dropped on X32/M32 and WING.**
   - **Where:** `StandardConsoleAction.sceneNumber` defaults to `"1.00"` (`GraphTypes.swift:1250`), while X32 (`ConsoleConnector.swift:1132`) and WING (`:2245`) parse it with `Int()`.
   - **Why the placeholder fix isn't enough:** it only changes the placeholder, and only for X32/M32 (`ConsoleGraphNodeView.swift:1787-1797`). WING still shows "1.00", and the stored value is still "1.00".

9. **Medium: X32 clamps out-of-range channels instead of rejecting them.** Channels 33 and up are rewritten as channel 32 (`ConsoleConnector.swift:867-891`), so a level action on channel 40 moves channel 32's fader. Source: [X32-PGM], which addresses aux ins as `/auxin/01-08`.

10. **Medium: Yamaha DM7 value typing is unconfirmed.**
    - **Addressing:** confirmed. [YAM-DM] uses one 1-based index for channel parameters, as Relay does.
    - **Typing:** every value goes out as an OSC string (`YamahaConsoleService.swift:108-120`, `:177-181`). [YAM-DM] allows "integer or string" but names no type tags. [YAM-PM] types the same parameters as `i:` int, so sending int32 for on, level and pan is the safer choice. No test checks the bytes.
    - **RIVAGE:** see problem 24.
    - **Source:** [YAM-DM], [YAM-PM].

11. **Medium (known issue, sized): CL/QL can't be controlled by IP at all.**
    - **Today:** recall is program-change only, needs a manual map plus a CoreMIDI interface, and can't be reached from the UI (problem 3).
    - **Available instead:** RCP on TCP 49280, which the scan already speaks read-only, offers scene recall, names, mute and fader for CL/QL (and for RIVAGE).
    - **Source:** [YAM-RCP], partly unofficial.

12. **Medium: the Qu action tables are wrong for Qu-16/24/32.** The mute and level tables (`GraphAutomationRuntime.swift:2834-2932`) are **confirmed correct for Qu-5/6/7** [AH-Qu567]. The legacy Qu-16/24/32 protocol is different [AH-Qu]: mutes are Note On (`9N CH 7F`, then `9N CH 00`), NRPN MSB = channel (inputs 20–3F, ST 40–42, mixes 60–66, LR 67), and the parameter goes in the LSB (17 fader, 16 pan). Relay has one Qu model (`ExternalDevices.swift:469`), so a Qu-16/24/32 gets the wrong bytes. Scene recall also differs: legacy Qu responds only in bank 1, scenes 1–100. Mute input numbers aren't capped at 32, so input 33 becomes ST1 (`:2837`).

13. **Low: the Qu device MIDI channel silently overrides each action's own channel.** See `GraphAutomationRuntime.swift:2761-2766`. Once a device channel is set, the per-action field does nothing.

14. **Low/Medium: dLive Surface scene recall is skipped silently.** `ConsoleConnector.swift:1817-1819` drops it with no error and no reason given in the code. [AH-dLive] makes no distinction between Surface and MixRack for any message, so there's no documented reason for the skip. Either recall on the Surface or report the skip instead of dropping it.

15. **Low: DiGiCo snapshot indices collide when "existing snapshots" is 1.**
    - **How:** the executor adds the existing count (`GraphActionExecutor.swift:1843-1849`, `:1773-1779`). The connector adds it again for indices ≤ 1 (`ConsoleConnector.swift:479-492`).
    - **Example:** with a count of 1, items 1 and 2 both land on snapshot 2.

16. **Low: Send-All recognizes only the canonical X32 IDs.** `GraphActionExecutor.swift:886` (and `ConsoleGraphNodeView.swift:381`) match only `Behringer_X32` and `Midas_M32`. A device saved under a legacy ID ("X32", "M32", "Behringer X32"), which the registry still accepts, gets `renameSnapshot`, which does nothing on X32.

17. **Low: the A&H connection never reads unsolicited traffic from the console.** If dLive pushes changes to connected clients, the receive buffer fills (`ConsoleConnector.swift:1774-1844`). Verify on hardware.

18. **Low: small capability-matrix inaccuracies.**
    - DiGiCo lists a `.midi` transport but has no MIDI path.
    - X32's `sceneStore` really means cues and snippets.
    - The capability matrix doesn't describe DiGiCo's mute, fader and macro actions.

19. **Low: dead code with a bad fallback.**
    - `GraphRuntime.evaluate` and `evaluateTriggerEvent` have no callers.
    - If they were revived, `triggerTextValue` would rename console channels to debug strings like `"wireless.sennheiser.batteryBelow 1A2B3C CH2"` (`GraphRuntime.swift:455-481`).

20. **Low: small mismatches with the protocol documents.**
    - **A&H name length:** Avantis 8 is confirmed [AH-Avantis]. [AH-dLive] states no limit, so Relay's 16 is unverified. SQ has no name message at all (problem 2).
    - **Avantis input range:** V2.0 firmware has 96 inputs (CH 00–5F) [AH-Avantis], but `chNote` rejects anything above 64 (`ConsoleConnector.swift:1590-1595`).
    - **WING `$actionidx`:** check what the index means (WING-COMP).
    - **WING channels:** add an upper bound of 40.

21. **Low: Vista addresses and argument types are unverified.** Check them against [VISTA].

The next five came out of the official-document check:

22. **High (Qu and SQ): a pan action moves the fader.** `quParameterNumber` sends `.channelPan` to `quLevelParameter` (`GraphAutomationRuntime.swift:2825`). Pan therefore goes out on the *level* parameter number (for example `BN 63 40 BN 62 00` for input 1 → LR), and the pan value lands on the fader. The full-left pan value `00 00` is −inf. Pan has its own table, starting at MSB `50` (input 1 → LR is `50 00`), with centre at `3F 7F`, and it works only toward stereo mixes. Source: [AH-Qu567], [AH-SQ].

23. **Medium (Qu): "Mix → LR" level writes input 1's aux send.** For a mix source with an LR destination, Relay returns `(0x40, 0x45 + n)` (`GraphAutomationRuntime.swift:2886`). In the Qu-5/6/7 table that is input 1 → aux n+1, and no mix-to-LR send exists. The mix master is `4F 01–0C`, which Relay already sends when the destination is a mix. Source: [AH-Qu567].

24. **High (RIVAGE PM): every OSC command is malformed.**
    - **Address:** [YAM-PM] gives every parameter an X and a Y index, with Y = 1 for channel parameters (`/yosc:req/set/MIXER:Current/InCh/Fader/Level/1/1 -32768`). Relay sends X only (`YamahaConsoleService.swift:106-121`, `:169`).
    - **Type:** level, on and pan are typed `i:` int. Relay sends strings (problem 10).
    - **Scene recall:** the spec uses `/yosc:req/ssrecallt_ex MIXER:Lib/Scene "5.00"` (1.00–999.99). Relay sends `scene_a` (`:128-129`). The code comment at `:316-318` says `MIXER:Lib/Scene` was the bug, citing the DM7 document, but the RIVAGE document says the opposite.
    - **Confirmed:** UDP 49900, names up to 8 characters, the level and pan scaling.
    - **Fix:** a RIVAGE branch that appends `/1`, sends int32 and uses `MIXER:Lib/Scene` for recall.

25. **Medium (VENUE): the transport labels invite a wrong setup.** [AVID]: the S6L's modes are TCP Client (the S6L connects out), TCP Server (the S6L listens) and UDP, which works over ECx only. Relay's `.tcp` is labelled "TCP Client" (`ExternalDevices.swift:265`), meaning Relay is the client, so the S6L must be set to **TCP Server**. Relay's UDP mode reaches an S6L only from a Mac on the ECx network. The labels and help text should say so.

26. **Medium (VENUE): level and pan values are ignored.** [AVID] lists the S6L's OSC triggers as "Message Received" (any value), "Integer" (>, <, =) and "Boolean". There is no float trigger. Relay sends level and pan as `,f` floats (`GraphAutomationRuntime.swift:2678`, `:2684`), so the S6L can only treat them as "message received" and the value carries no meaning. Either drop the value or send an integer the operator can compare against.

27. **Low (DiGiCo): failed UDP sends are replayed later, in reverse order.** When a send fails (for example, no route to the console), `OSCClient` puts the packet back at the *front* of the queue (`ConsoleConnector.swift:400-408`). The next send rebuilds the connection, and once it's ready the whole queue is flushed (`:385-392`). So a mute or snapshot command that failed earlier goes out when the network returns. Several failures come back in reverse order, and the queue has no limit. UDP sends rarely fail, so this matters less than problem 1, but the fix is the same: drop or time-limit queued commands. Source: [REPO], [APPLE].

## Fixes made (groups A, G and B)

Nothing here was tried on a console. Every byte-level change has a test built from the
examples in the official documents (`RelayTests/ConsoleProtocolBytesTests.swift`).

**A. Connection safety**
- **Problem 1, fixed.** The A&H, Qu and VENUE-TCP connectors now give up after 3 seconds
  (`ConsoleTransportTimeouts.tcpConnect`). They treat `.waiting` as a failure and cancel the
  connection, so a console that comes back later never receives old commands. A new A&H
  connect cancels the previous connection first. The Qu connector closes its connection
  when each batch ends.
- **Problem 7, fixed.** `ConsoleConnector.execute` now returns a `ConsoleExecutionResult`, and
  the registry combines the results across devices. The node shows "Failed", with the first
  reason and a count of the rest, when any of these happen:
  - a connect fails or a send errors;
  - a command isn't supported on that console;
  - a scene number is out of range or not a number;
  - the device is missing or disabled;
  - an action can't be built, such as a Standard mute set to "Toggle".
  
  The Send-All path is covered in the second round.
- **Problems 14 and 8** were reported as failures in this round and fixed in the second.
- **Problem 27, fixed.** Queued UDP packets older than 3 seconds are dropped instead of being
  sent. The queue holds at most 256 packets, and the oldest are dropped first. A failed send is
  no longer queued again.

**G. Protocol fixes**
- **Problem 22, fixed for Qu-5/6/7.** Pan now uses its own table, which is the matching level
  parameter with 0x10 added to the MSB (Ip1 → LR `50 00`, Ip24 → Aux5&6 `52 5C`). There is no
  pan parameter for masters, DCAs, mute groups or FX sends, so those actions are rejected.
  SQ never used this builder.
- **Problem 23, fixed.** A mix or LR source means that bus's master fader (`4F 01–0C`, LR
  `4F 00`) for any destination except an FX send.
- **Problems 24 and 10, fixed.**
  - **RIVAGE PM:** addresses now end in `/X/1`, and on, level and pan go out as int32.
    Scene recall always sends `MIXER:Lib/Scene` and checks the range 1.00–999.99.
  - **DM series:** also sends int32 now, and checks the range 1.00–499.99. An out-of-range
    scene reports a failure.
- **Problem 20, partly fixed.** Avantis takes inputs 1–96 for names and channel sync, and
  name refresh now asks for 96. SQ recall is capped at 300; see B. Still open: the dLive name
  length (16) and the two WING checks.
- **Problem 12, documented, not built.** Settings now says only Qu-5/6/7 is supported, and
  that legacy Qu-16/24/32 uses a different protocol. Inputs past 32 are now rejected instead
  of turning into ST1.
- The remaining Qu-5/6/7 sends (USB, ST, groups and FX returns to auxes and FX sends) were
  added in the second round.

**B. SQ correctness**
- **Problem 2, fixed.**
  - **MIDI channel:** the scan's channel is now saved with each new A&H device (dLive and
    Avantis from the name reply, SQ from its NRPN answer). Devices added before this change
    keep their stored channel; scan again or set it by hand.
  - **Names:** marked unsupported. The SQ connector reports a failure instead of sending
    dLive SysEx. Settings hides channel-name sync for SQ, and the automation's name refresh
    skips SQ instead of probing it.
  - **Scenes:** recall is capped at 300.

**Needs checking on hardware:** RIVAGE and DM int32 values, Qu pan, and the connect timeout
against a real console that is switched off.

## Second round (groups C, D, F and I)

Nothing here was tried on a console either. The tests are in
`RelayTests/ConsoleControlFixesTests.swift`.

**C. Scene recall**
- **Problem 3, fixed.** The Standard actions editor now appears for every console with a
  supported Standard action, not only for consoles with mute, level or pan. dLive, Avantis,
  SQ and CL/QL get "Scene Recall". The editor's menu lists only what the linked console
  supports (`ExternalDeviceConfig.supportedStandardActionKinds`), and the runtime uses the
  same list. Qu and DiGiCo keep their own editors.
- **Problem 8, fixed.** One parser (`ConsoleSceneNumber`) now reads scene numbers for X32/M32,
  WING, A&H and Qu. It accepts `"12"`, `"12.0"` and `"12.00"`, so saved actions with the old
  `"1.00"` default now recall scene 1. It also reads the number before a label
  (`"12 | Walk-in"`). A new action starts with that console's format: `"1.00"` for Yamaha,
  `"1"` for the others.
- **Problem 14, fixed.** A dLive Surface now gets scene recall. The dLive document treats
  Surface and MixRack the same for every message. If Relay's Surface port is wrong, the
  connect times out and the node reports it.

**Send-All**
- **Problem 7, now complete.** A failed channel-name or snapshot send now shows on every
  console node linked to that device, whether it came from Send-All or from the node's own
  Send buttons. A node with no action section shows it too.

**D. VENUE TCP framing**
- **Problem 4, fixed.** TCP sends are now framed. A new "OSC version" setting appears when
  the transport is TCP:
  - **OSC 1.1 (SLIP)**, the default: double-ended SLIP.
  - **OSC 1.0 (length prefix):** a big-endian int32 size before each packet.

  The help text says to match the version set on the S6L ("1.1" or "1.0/Auto"). Which one
  the S6L expects in each mode still needs a check on hardware.

**F. Small bugs**
- **Problem 6, fixed.** The registry remembers which model each cached connector was built
  for. A model change closes the old connector's connection (A&H TCP, X32 UDP on local port
  10024, DiGiCo UDP) and builds a new one.
- **Problem 9, fixed.** X32 rejects channels outside 1–32 for names, mute, level and pan, and
  reports it, instead of writing to channel 32.
- **Problem 15, fixed.** The DiGiCo connector no longer adds the "existing snapshots" count;
  the callers already do. With a count of 1, items 1 and 2 no longer land on the same snapshot.
- **Problem 16, fixed.** `AudioConsoleModel.from(identifier:)` now accepts the legacy X32/M32
  IDs ("X32", "M32", "Behringer X32", "Midas M32"). Send-All, the console node, Settings, the
  group node and channel completion use one check (`X32ModelIdentifier`).

**I. VENUE semantics**
- **Problem 25, fixed.** The transport menu now reads "TCP (S6L set to TCP Server)" and "UDP
  (ECx network only)", with help text for each.
- **Problem 26, fixed.** Level goes out as whole dB (−90 to 10), and pan goes out as −100 to
  100, both as int32 for the S6L's Integer trigger. Mute is still a Boolean, and scene recall
  is still `true`. Settings explains which trigger each action needs.

**Qu sends**
- Every Qu-5/6/7 send now comes from one rule. Each source has a channel number (inputs
  00–1F, ST1 20, ST2 22, USB 24, groups 30–3B, FX returns 3C–41). A send to Aux n is
  `0x44 + ch×12 + (n−1)` above `40 00`, and a send to FX n is `0x14 + ch×4 + (n−1)` above
  `4C 00`.
  - Checked against every table in [AH-Qu567], including the document's examples (USB → Aux5
    `43 78`, Grp4 → Aux8 `45 2F`, FX2Rtn → Aux3 `46 22`, FX1Rtn → FX1 `4E 04`).
  - A group can't send to its own mix, as the table shows.
- **Pan to Aux 1–6** uses the pair's odd aux, as the document says for stereo destinations,
  so "Aux6" pans Aux5&6. A group can't pan into its own pair.

**Still open**
- **E. dLive TLS (problem 5):** needs a decision on certificate trust (trust on first use, or
  pinning) and a hardware check of the login format.
- **H. Yamaha over RCP (problem 11):** a larger feature.
- **Problem 12:** legacy Qu-16/24/32 is still documented as unsupported, not built.
- **Low-severity problems 13, 17, 18, 19 and 21,** plus the dLive name length and the WING
  checks from problem 20.

## Third round (E, the low-severity problems, WING and Vista)

Your decisions: trust on first use for dLive TLS; skip Yamaha RCP (H) for now; keep the note for
legacy Qu-16/24/32 (problem 12); fetch the Vista and WING sources and flag the unofficial ones.

**Done**
- **E. dLive TLS (problem 5): trust on first use.**
  - The TLS options now have a verify block (`sec_protocol_options_set_verify_block`). It hashes
    the console's leaf certificate with SHA-256 (`TLSCertificatePin`, `ConsoleConnector.swift`).
  - The first time a TLS connection succeeds, Relay saves that fingerprint in the device's settings
    (`consoleTLSCertificateSHA256`). After that it refuses any other certificate and reports:
    "The console's TLS certificate isn't the one Relay trusted before…".
  - Settings shows the trusted fingerprint under the TLS options, with a **Forget Certificate**
    button for a replaced or reset console. With nothing saved yet, it explains that Relay will
    trust the first certificate it sees.
  - A scan or snapshot merge never clears a saved fingerprint. Changing the fingerprint reconnects.
  - Still unchecked on hardware: the login format (`"%02X,password"`) and the Surface ports
    51328/51329, both from problem 5.
- **Problem 17:** the A&H connection now closes as soon as each batch of commands is sent, so
  the console's unsolicited traffic can't pile up in an unread buffer. The next command opens a
  fresh connection, which the 3 s connect timeout from group A keeps bounded.
- **Problem 18:** DiGiCo and X32/M32 now list only the OSC transport. Comments on
  `ConsoleCapabilities` say that X32's `sceneStore` means writing cues and snippets, and that
  DiGiCo's mute, fader and macro actions come from DiGiCo's own action editor, not the Standard actions.
- **Problem 19:** the dead link evaluator in `GraphRuntime.swift` (`evaluate`,
  `evaluateTriggerEvent`, `pollTriggerEvents` and their helpers, 303 lines) is removed. Trigger
  automation runs through `GraphAutomationRuntime`. The `GraphEvent` enum is now unused but kept.
- **WING (problem 20):** channels are limited to 1–40 and scenes to 1–16384, from [WING-COMP].
  Out-of-range commands now fail with a message on the node instead of being sent.
- **Vista (problem 21):** "Back" sent `spbPlayBack`, which isn't a Vista address, so the button
  did nothing. It now sends `spbPauseBack` (item 32 in [VISTA]), and the command is labelled
  "Pause/Back" to match. Saved graphs keep working: the stored value is still `back`. The other
  addresses match [VISTA]. See the Vista table above.

**Closed: not a bug**
- **Problem 13:** a Qu action has no editor for its own MIDI channel; only the device's MIDI
  Channel setting can be edited, and it applies to every action. The per-action value exists only
  in older saved data, so the device setting winning is the right behaviour.

**Left as is, by choice**
- **H. Yamaha over RCP (problem 11)** is skipped for now.
- **Problem 12:** legacy Qu-16/24/32 stays documented as unsupported.

**Still unverified**
- The Vista button value: Relay sends `T`/`F`, [VISTA] writes `1`/`0`, and [VISTA-COMP] sends strings.
- The dLive name length (16): [AH-dLive] states no limit.
- WING: whether library folders count toward `$actionidx`. The WING limits come from an
  unofficial source.

**Follow-up**
- The dLive TLS password is still stored as plain text in the device settings. The Keychain would
  be better, but Keychain prompts can hang development builds, so it needs care.

**Tests:** new file `RelayTests/ConsoleAuditRound3Tests.swift` covers the fingerprint hash and
matching, the saved fingerprint surviving a save and load, the WING limits, the DiGiCo and X32
transports, and the Vista Pause/Back address.

## Suggested fix groups (for you to pick)

- **A. Connection safety** (problems 1, 7, 27). **Done; see above.** Add a connect timeout and treat `.waiting` as failure in the A&H, Qu and VENUE-TCP connectors. Cancel orphaned connections. Drop queued commands instead of sending them late. Have connectors return a result, so nodes report real failures.
- **B. SQ correctness** (problem 2). **Done; names marked unsupported, no NRPN connector.** Save the scanned MIDI channel for A&H (the SQ document states no factory default, so the scanned value is the only reliable one). Cap SQ recall at 300 scenes. Mark SQ names unsupported, or route SQ to an NRPN connector that reuses the existing tables (with the pan fix from G).
- **C. Make scene recall reachable** (problems 3, 8, 14). **Done in the second round.** show the Standard "Scene Recall" action whenever `sceneRecall == .supported`, not only for mute/level/pan consoles. Default the scene field per console. Report the Surface skip.
- **D. VENUE TCP framing** (problem 4). **Done: SLIP or length prefix, set to match the S6L.** this first needs the framing VENUE uses, from [AVID].
- **E. dLive TLS** (problem 5). **Done in the third round: trust on first use.** add a verify block (trust on first use, or pin the console's certificate) and check the auth format.
- **F. Small bugs** (problems 6, 9, 15, 16). **Done in the second round.** invalidate cached connectors on model change, reject out-of-range X32 channels, fix the DiGiCo double offset, and accept legacy X32 IDs.
- **G. Protocol fixes from the official documents** (problems 10, 12, 20, 22–24). **Done; Qu-16/24/32 documented only.** Each with byte-level tests built from the documents' own examples:
  - Qu/SQ pan table (22) and the mix-master fix (23).
  - The RIVAGE `/X/1` address, int32 values and `MIXER:Lib/Scene` recall (24); int32 for DM7 too (10).
  - The SQ 300-scene cap; Avantis inputs up to 96 (20).
  - Legacy Qu-16/24/32 (12): either a separate model with its own tables, or a note that only Qu-5/6/7 is supported.
- **I. VENUE semantics** (problems 25, 26). **Done in the second round.** clearer transport labels and help text, and integer or valueless sends in place of floats. This can go together with D.
- *Downloaded documents:* already done (the verification section). Vista was checked in the third round. X32, WING and DiGiCo have no official third-party spec.
- **H. Yamaha over RCP** (problem 11). **Skipped for now, by choice.** a larger feature. It would move CL/QL, and possibly RIVAGE, onto TCP 49280.
