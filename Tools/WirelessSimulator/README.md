# Wireless simulator

`relay_wireless_sim.py` runs fake Shure and Sennheiser receivers on this Mac so
Relay's wireless features can be tested without hardware. It needs only
Python 3 (no packages).

It is a test fixture, not a reference. The Shure keys follow Shure's published
command-string pages for ULX-D, Axient Digital and SLX-D, and what real QLX-D
receivers and PSM1000 P10T transmitters answered. The Sennheiser replies follow
Relay's own parsers. Real receivers can still differ (firmware,
padding, unsupported keys), so confirm anything surprising on real gear.

## The default rig

All on 127.0.0.1. Ports start at `--base-port` (default 23200).

| Label     | Device             | Protocol            | Port  | Channels |
|-----------|--------------------|---------------------|-------|----------|
| `ulxd`    | ULXD4Q             | Shure TCP           | 23201 | 4 |
| `axient`  | AD4Q               | Shure TCP           | 23202 | 4 |
| `slxd`    | SLXD4D             | Shure TCP           | 23203 | 2 |
| `iem`     | P10T (PSM1000)     | Shure TCP           | 23204 | 2 |
| `charger` | SBC240             | Shure TCP           | 23211 | 2 bays |
| `ewdx`    | EW-DX EM 4 Dante   | SSC v1 JSON / UDP   | 23221 | 4 |
| `d6000`   | EM 6000            | JSON / UDP          | 23222 | 2 |
| `g4`      | EW G4 500          | MCP text / UDP      | 23223 | 1 |

The default frequency plan has no close spacing or third-order intermod hits.
The `conflicts` scenario adds some.

The P10T answers like the real ones: `REPORT` instead of `REP`, a command counts
only once its line ends in a line break, and keys it doesn't have get no reply
at all rather than `REP ERR`. It streams `AUDIO_IN_LVL_L`/`_R` on its own. `status`
lists what it ignored.

## Running it against Relay

Don't point your everyday Relay at it. Use a copy with its own settings, so
your real receivers and pairings are left alone:

1. Copy `Relay.app`. In the copy's `Info.plist`, set `CFBundleIdentifier` to
   `app.relay.Relay.simtest` and add `SUEnableAutomaticChecks` = `NO`. Then
   re-sign it: `codesign --force --deep -s - "Relay SimTest.app"`.
2. Seed the copy's settings with the simulator's devices. Print them with
   `python3 relay_wireless_sim.py --print-devices` and store the JSON as the
   `external_devices_v1` data value in the `app.relay.Relay.simtest` domain.
   Also set `relay_preview_features_enabled` to `YES` for the Shure Overview.
3. Start the simulator, then open the copy. Add a Shure Overview tile (it
   includes the Sennheiser receivers), or single Shure or Sennheiser tiles.
4. For the charger, add `127.0.0.1`, port `23211` in the Overview's charger
   settings.

`~/Library/Application Support/Relay/SharedValues.json` is shared by every
copy of Relay, whatever its bundle identifier. Back it up before running the
copy, and put it back afterwards: the copy adds `sim_*` values to it and marks
your values stale when it quits.

When you're done, delete the copy's settings with
`defaults delete app.relay.Relay.simtest`.

## Testing the network scan

`--bonjour` announces the EW-DX as `_ssc._udp`, the way a real EW-DX does, so
Settings › External Devices › Scan Network lists it. It uses macOS's `dns-sd`
with a made-up host name (`relay-sim-ewdx.local`) that points at 127.0.0.1, so
nothing is offered to the rest of the network. The EW-DX also answers the
scan's identity question (`/device/identity/product` and `/device/name`), so
the row shows "SIM EW-DX" and the model is filled in when you add it.

The EM 6000 and G4 aren't announced: Relay finds those models only when they're
added by IP.

## Controlling it while it runs

Send lines to the control port (default 127.0.0.1:47999):

```bash
printf 'tx ulxd 2 off\n' | nc 127.0.0.1 47999
```

Send `help` for the full list. Common ones:

| Command | Effect |
|---------|--------|
| `status` | Every device and channel, and which commands each receiver rejected |
| `tx <dev> <ch> on\|off` | Transmitter on or off (for `iem`: RF on the air or RF-muted) |
| `batt <dev> <ch> <percent>` | Set the battery |
| `drain <dev> <ch> <pct/min>` | Battery drain per real minute |
| `fade <dev> <ch> <dB>` | Extra RF loss (40 is the edge of range) |
| `int` / `enc <dev> <ch> on\|off` | Interference or encryption mismatch (Shure) |
| `freq <dev> <ch> <kHz>`, `name <dev> <ch> <name>`, `mute <dev> <ch> on\|off` | Change a channel |
| `drop <dev> <seconds>` | The receiver leaves the network |
| `bay <ch> <percent>\|empty\|hot\|error` | Charger bay |
| `scenario <name>` | `show`, `conflicts`, `lowbatt`, `rf`, `chaos` |

`--scenario <name>` runs a scenario at start. `--drain <pct/min>` drains every
transmitter.

## Scenarios

- `show`: a two-and-a-half-minute run of transmitter dropouts, low battery,
  RF fade, interference, an encryption mismatch, a receiver drop and charger
  faults.
- `conflicts`: two channels too close together, plus one intermod hit.
- `lowbatt`: low batteries across Shure and Sennheiser, one draining fast.
- `rf`: weak RF on one channel per family.
- `chaos`: a random event every 3 seconds until you stop it.
