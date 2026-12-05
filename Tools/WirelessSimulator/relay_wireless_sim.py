#!/usr/bin/env python3
"""Fake Shure and Sennheiser wireless gear for testing Relay without hardware.

Runs on this Mac (127.0.0.1 by default) and speaks the same network protocols
Relay uses with real receivers:

  * Shure ULX-D / QLX-D, Axient Digital and SLX-D receivers: TCP command
    strings (`< GET 1 CHAN_NAME >` / `< REP 1 CHAN_NAME {Vocal 1} >`), with
    SAMPLE metering once METER_RATE is set, and unprompted REP updates when a
    value changes, as real receivers send.
  * Shure SBC networked chargers: TCP command strings (`GET 0 ALL`).
  * Sennheiser EW-DX (SSC v1 JSON over UDP), Digital 6000 (JSON over UDP)
    and EW G4 (MCP text over UDP).

The Shure keys follow Shure's published command-string references for each
family (ULX-D, Axient Digital, SLX-D); the Sennheiser replies follow Relay's
own parsers. It is a test fixture, not a reference: real hardware
can differ in details this file can't know (firmware versions, padding,
unsupported keys).

Usage:
    python3 relay_wireless_sim.py                 # default rig, see --help
    python3 relay_wireless_sim.py --scenario show # run the scripted show
    python3 relay_wireless_sim.py --print-devices # Relay device settings
    python3 relay_wireless_sim.py --bonjour       # also announce the EW-DX for scans

Control it while it runs by sending lines to the control port
(default 127.0.0.1:47999), for example:
    printf 'tx ulxd 2 off\\n' | nc 127.0.0.1 47999
Send `help` for the command list.
"""

import argparse
import asyncio
import atexit
import json
import math
import os
import random
import shutil
import signal
import subprocess
import sys
import time
import uuid

HOST = "127.0.0.1"


def log(msg):
    print(time.strftime("%H:%M:%S"), msg, flush=True)


# ---------------------------------------------------------------------------
# Shure receivers
# ---------------------------------------------------------------------------

SHURE_MODELS = {
    # model: (family, channel count, transmitter type when on)
    "ULXD4Q": ("ulxd", 4, "ULXD2"),
    "ULXD4D": ("ulxd", 2, "ULXD2"),
    "ULXD4": ("ulxd", 1, "ULXD2"),
    "QLXD4": ("ulxd", 1, "QLXD2"),
    "AD4Q": ("axient", 4, "AD2"),
    "AD4D": ("axient", 2, "AD2"),
    "SLXD4D": ("slxd", 2, "SLXD2"),
    "SLXD4": ("slxd", 1, "SLXD2"),
}

FULL_BATTERY_MINUTES = 600  # a fresh Shure rechargeable runs about 10 hours


class ShureChannel:
    def __init__(self, index, name, freq_khz, tx_type, battery):
        self.index = index
        self.name = name
        self.freq_khz = freq_khz
        self.tx_type = tx_type
        self.tx_on = True
        self.battery = float(battery)          # percent
        self.drain_per_minute = 0.0            # percent per real minute; set by --drain
        self.fade_db = 0.0                     # extra path loss on both antennas
        self.base_dbm = {"A": -52.0 - index * 2, "B": -58.0 - index}
        self.gain_raw = 18 + 12                # 0-60, 18 = 0 dB
        self.muted = False
        self.interference = False
        self.encryption_error = False
        self.lock = "NONE"                     # NONE / MENU / POWER / ALL
        self.meter_rate_ms = 0
        self.next_sample_at = 0.0
        self.talk_phase = random.random() * 10

    # Live readings -------------------------------------------------------
    def dbm(self, antenna):
        if not self.tx_on:
            return -108.0 + random.uniform(-2, 2)
        return self.base_dbm[antenna] - self.fade_db + random.uniform(-3, 3)

    def audio_dbfs(self):
        """Speech-like level in dBFS, quiet when the transmitter is off or muted."""
        if not self.tx_on or self.muted:
            return -60.0
        t = time.time() + self.talk_phase
        envelope = (math.sin(t * 0.7) + 1) / 2          # phrases
        syllables = abs(math.sin(t * 9.0))               # syllables
        return -45.0 + 38.0 * envelope * syllables + random.uniform(-2, 2)

    def battery_minutes(self):
        return int(round(self.battery / 100.0 * FULL_BATTERY_MINUTES))

    def battery_bars(self):
        return min(5, int(math.ceil(self.battery / 20.0))) if self.battery > 0 else 0

    def active_antennas(self):
        if not self.tx_on:
            return "XX"
        a = self.dbm("A") > -95
        b = self.dbm("B") > -95
        return ("A" if a else "X") + ("B" if b else "X")


def rssi_led_bitmap(dbm):
    """Axient RSSI_LED_BITMAP: low five bits are the LED ladder, bit 5 is overload."""
    if dbm > -30:
        return 0x3F
    for bars, floor in ((5, -60), (4, -70), (3, -80), (2, -88), (1, -97)):
        if dbm > floor:
            return (1 << bars) - 1
    return 0


def audio_led_bitmap(dbfs):
    lit = max(0, min(8, int((dbfs + 60) / 7.5)))
    return (1 << lit) - 1


class ShureReceiver:
    kind = "shure"

    def __init__(self, label, model, port, device_name, channel_specs):
        self.label = label
        self.model = model
        self.family, count, tx_type = SHURE_MODELS[model]
        self.port = port
        self.device_name = device_name
        self.channels = {}
        for i in range(1, count + 1):
            name, freq, battery = channel_specs[i - 1]
            self.channels[i] = ShureChannel(i, name, freq, tx_type, battery)
        self.clients = set()
        self.dropped_until = 0.0
        self.server = None
        self.commands_seen = 0
        self.errors_sent = 0
        self.rejected = {}  # "VERB KEY" -> count of REP ERR replies

    # Wire format -----------------------------------------------------------
    def braced(self, text):
        width = 8 if self.family == "ulxd" else 31
        return "{" + text[:width].ljust(width) + "}"

    def value_lines(self, ch_index, key, arg=None):
        """REP lines (without brackets) for one key, or None if the model lacks it."""
        if ch_index == 0:
            if key == "MODEL" and self.model == "QLXD4":
                return None  # real QLXD4s (firmware 2.7.1) answer GET MODEL with REP ERR
            return {
                "MODEL": [f"REP 0 MODEL {self.braced(self.model)}"],
                "DEVICE_ID": [f"REP 0 DEVICE_ID {self.braced(self.device_name)}"],
                "FW_VER": [f"REP 0 FW_VER {{2.7.6.0}}"],
            }.get(key)
        ch = self.channels.get(ch_index)
        if ch is None:
            return None
        on = ch.tx_on
        fam = self.family
        n = ch_index
        common = {
            "CHAN_NAME": lambda: [f"REP {n} CHAN_NAME {self.braced(ch.name)}"],
            "FREQUENCY": lambda: [f"REP {n} FREQUENCY {ch.freq_khz:07d}"],
            "AUDIO_GAIN": lambda: [f"REP {n} AUDIO_GAIN {ch.gain_raw:03d}"],
            "AUDIO_MUTE": lambda: [f"REP {n} AUDIO_MUTE {'ON' if ch.muted else 'OFF'}"],
            "METER_RATE": lambda: [f"REP {n} METER_RATE {ch.meter_rate_ms:05d}"],
        }
        if fam == "ulxd":
            specific = {
                "BATT_CHARGE": lambda: [f"REP {n} BATT_CHARGE {int(ch.battery) if on else 255:03d}"],
                "BATT_BARS": lambda: [f"REP {n} BATT_BARS {ch.battery_bars() if on else 255:03d}"],
                "BATT_RUN_TIME": lambda: [f"REP {n} BATT_RUN_TIME {ch.battery_minutes() if on else 65535:05d}"],
                "BATT_TYPE": lambda: [f"REP {n} BATT_TYPE {'LION' if on else 'UNKN'}"],
                "RX_RF_LVL": lambda: [f"REP {n} RX_RF_LVL {max(0, int(max(ch.dbm('A'), ch.dbm('B')) + 128)):03d}"],
                "RF_ANTENNA": lambda: [f"REP {n} RF_ANTENNA {ch.active_antennas()}"],
                "AUDIO_LVL": lambda: [f"REP {n} AUDIO_LVL {max(0, int(ch.audio_dbfs() + 50)):03d}"],
                "TX_TYPE": lambda: [f"REP {n} TX_TYPE {ch.tx_type if on else 'UNKN'}"],
                "TX_MENU_LOCK": lambda: [f"REP {n} TX_MENU_LOCK {('ON' if ch.lock in ('MENU', 'ALL') else 'OFF') if on else 'UNKN'}"],
                "TX_PWR_LOCK": lambda: [f"REP {n} TX_PWR_LOCK {('ON' if ch.lock in ('POWER', 'ALL') else 'OFF') if on else 'UNKN'}"],
                "RF_INT_DET": lambda: [f"REP {n} RF_INT_DET {'CRITICAL' if ch.interference else 'NONE'}"],
                "ENCRYPTION_WARNING": lambda: [f"REP {n} ENCRYPTION_WARNING {'ON' if ch.encryption_error else 'OFF'}"],
            }
        elif fam == "axient":
            def rssi(antenna_arg):
                ants = ["A", "B"] if antenna_arg in (None, "0") else [("A", "B")[int(antenna_arg) - 1]]
                return [f"REP {n} RSSI {1 if a == 'A' else 2} {max(0, int(ch.dbm(a) + 120)):03d}" for a in ants]

            def rssi_bitmap(antenna_arg):
                ants = ["A", "B"] if antenna_arg in (None, "0") else [("A", "B")[int(antenna_arg) - 1]]
                return [f"REP {n} RSSI_LED_BITMAP {1 if a == 'A' else 2} {rssi_led_bitmap(ch.dbm(a)):03d}" for a in ants]

            specific = {
                "TX_BATT_CHARGE_PERCENT": lambda: [f"REP {n} TX_BATT_CHARGE_PERCENT {int(ch.battery) if on else 255:03d}"],
                "TX_BATT_BARS": lambda: [f"REP {n} TX_BATT_BARS {ch.battery_bars() if on else 255:03d}"],
                "TX_BATT_MINS": lambda: [f"REP {n} TX_BATT_MINS {ch.battery_minutes() if on else 65535:05d}"],
                "TX_DEVICE_ID": lambda: [f"REP {n} TX_DEVICE_ID {self.braced(ch.name if on else '')}"],
                "RSSI": lambda: rssi(arg),
                "RSSI_LED_BITMAP": lambda: rssi_bitmap(arg),
                "CHAN_QUALITY": lambda: [f"REP {n} CHAN_QUALITY {(5 if ch.fade_db < 30 else 2) if on else 255:03d}"],
                "AUDIO_LEVEL_RMS": lambda: [f"REP {n} AUDIO_LEVEL_RMS {max(0, int(ch.audio_dbfs() + 117)):03d}"],
                "AUDIO_LEVEL_PEAK": lambda: [f"REP {n} AUDIO_LEVEL_PEAK {max(0, int(ch.audio_dbfs() + 123)):03d}"],
                "AUDIO_LED_BITMAP": lambda: [f"REP {n} AUDIO_LED_BITMAP {audio_led_bitmap(ch.audio_dbfs()):03d}"],
                "TX_MODEL": lambda: [f"REP {n} TX_MODEL {ch.tx_type if on else 'UNKNOWN'}"],
                "TX_LOCK": lambda: [f"REP {n} TX_LOCK {ch.lock if on else 'UNKN'}"],
                "INTERFERENCE_STATUS": lambda: [f"REP {n} INTERFERENCE_STATUS {'DETECTED' if ch.interference else 'NONE'}"],
                "ENCRYPTION_STATUS": lambda: [f"REP {n} ENCRYPTION_STATUS {'ERROR' if ch.encryption_error else 'OK'}"],
            }
        else:  # slxd
            def slxd_rssi(antenna_arg):
                ants = ["A", "B"] if antenna_arg in (None, "0") else [("A", "B")[int(antenna_arg) - 1]]
                return [f"REP {n} RSSI {1 if a == 'A' else 2} {max(0, int(ch.dbm(a) + 120)):03d}" for a in ants]

            common.pop("AUDIO_MUTE")
            specific = {
                "TX_MODEL": lambda: [f"REP {n} TX_MODEL {ch.tx_type if on else 'UNKNOWN'}"],
                "TX_BATT_BARS": lambda: [f"REP {n} TX_BATT_BARS {ch.battery_bars() if on else 255:03d}"],
                "TX_BATT_MINS": lambda: [f"REP {n} TX_BATT_MINS {ch.battery_minutes() if on else 65535:05d}"],
                "RSSI": lambda: slxd_rssi(arg),
                "AUDIO_LEVEL_PEAK": lambda: [f"REP {n} AUDIO_LEVEL_PEAK {max(0, int(ch.audio_dbfs() + 123)):03d}"],
                "AUDIO_LEVEL_RMS": lambda: [f"REP {n} AUDIO_LEVEL_RMS {max(0, int(ch.audio_dbfs() + 117)):03d}"],
            }
        fn = common.get(key) or specific.get(key)
        return fn() if fn else None

    def all_keys(self, ch_index):
        if ch_index == 0:
            return ["DEVICE_ID", "FW_VER"] if self.model == "QLXD4" else ["MODEL", "DEVICE_ID", "FW_VER"]
        keys = ["CHAN_NAME", "FREQUENCY", "AUDIO_GAIN", "AUDIO_MUTE", "METER_RATE"]
        if self.family == "ulxd":
            keys += ["BATT_CHARGE", "BATT_BARS", "BATT_RUN_TIME", "BATT_TYPE", "RX_RF_LVL",
                     "RF_ANTENNA", "AUDIO_LVL", "TX_TYPE", "TX_MENU_LOCK", "TX_PWR_LOCK", "RF_INT_DET",
                     "ENCRYPTION_WARNING"]
        elif self.family == "axient":
            keys += ["TX_BATT_CHARGE_PERCENT", "TX_BATT_BARS", "TX_BATT_MINS", "TX_DEVICE_ID", "RSSI",
                     "RSSI_LED_BITMAP", "CHAN_QUALITY", "AUDIO_LEVEL_RMS", "AUDIO_LEVEL_PEAK", "TX_MODEL",
                     "TX_LOCK", "INTERFERENCE_STATUS", "ENCRYPTION_STATUS"]
        else:
            keys = ["CHAN_NAME", "FREQUENCY", "AUDIO_GAIN", "METER_RATE", "TX_MODEL", "TX_BATT_BARS", "TX_BATT_MINS"]
        return keys

    def sample_line(self, ch):
        n = ch.index
        if self.family == "axient":
            q = (5 if ch.fade_db < 30 else 2) if ch.tx_on else 0
            dbfs = ch.audio_dbfs()
            a, b = ch.dbm("A"), ch.dbm("B")
            return (f"SAMPLE {n} ALL {q:02d} {audio_led_bitmap(dbfs):03d} {max(0, int(dbfs + 123)):03d} "
                    f"{max(0, int(dbfs + 117)):03d} {ch.active_antennas()} {rssi_led_bitmap(a):03d} "
                    f"{max(0, int(a + 120)):03d} {rssi_led_bitmap(b):03d} {max(0, int(b + 120)):03d}")
        rf = max(0, int(max(ch.dbm("A"), ch.dbm("B")) + 128))
        aud = max(0, int(ch.audio_dbfs() + 50))
        if self.family == "ulxd":
            return f"SAMPLE {n} ALL {ch.active_antennas()} {rf:03d} {aud:03d}"
        dbfs = ch.audio_dbfs()
        rssi = max(0, int(max(ch.dbm("A"), ch.dbm("B")) + 120))
        return f"SAMPLE {n} ALL {max(0, int(dbfs + 123)):03d} {max(0, int(dbfs + 117)):03d} {rssi:03d}"

    # Commands ------------------------------------------------------------
    def handle_command(self, text):
        """Returns (replies to the sender, lines to broadcast to every client)."""
        replies, broadcast = self._handle_command(text)
        if replies == ["REP ERR"]:
            parts = text.split()
            label = " ".join(p.upper() for p in parts[:3:2]) if len(parts) >= 3 else text.strip()
            self.rejected[label] = self.rejected.get(label, 0) + 1
        return replies, broadcast

    def _handle_command(self, text):
        self.commands_seen += 1
        parts = text.split()
        if len(parts) < 3:
            return ["REP ERR"], []
        verb, target, key = parts[0].upper(), parts[1], parts[2].upper()
        try:
            ch_index = int(target)
        except ValueError:
            return ["REP ERR"], []
        targets = [ch_index] if ch_index != 0 or key in ("MODEL", "DEVICE_ID", "FW_VER") else [0] + list(self.channels)
        if ch_index == 0 and key == "ALL":
            targets = [0] + list(self.channels)

        if verb == "GET":
            out = []
            for t in targets:
                keys = self.all_keys(t) if key == "ALL" else [key]
                for k in keys:
                    lines = self.value_lines(t, k, parts[3] if len(parts) > 3 else None)
                    if lines is not None:
                        out += lines
            if not out:
                self.errors_sent += 1
                return ["REP ERR"], []
            return out, []

        if verb == "SAMPLE":
            channels = list(self.channels.values()) if ch_index == 0 else [self.channels.get(ch_index)]
            if self.family in ("axient", "slxd") and ch_index == 0:
                # Real AD4Q answers the channel-0 broadcast form with REP ERR.
                self.errors_sent += 1
                return ["REP ERR"], []
            return [self.sample_line(c) for c in channels if c], []

        if verb == "SET":
            ch = self.channels.get(ch_index)
            value = " ".join(parts[3:])
            if ch is None or not value:
                self.errors_sent += 1
                return ["REP ERR"], []
            if key == "METER_RATE":
                ch.meter_rate_ms = int(value) if value.isdigit() else 0
                if 0 < ch.meter_rate_ms < 100:
                    ch.meter_rate_ms = 100
                return [], self.value_lines(ch_index, key)
            if key == "AUDIO_GAIN":
                if value.upper().startswith(("INC", "DEC")):
                    step = int(value.split()[-1]) if len(value.split()) > 1 else 1
                    ch.gain_raw += step if value.upper().startswith("INC") else -step
                else:
                    ch.gain_raw = int(value)
                ch.gain_raw = max(0, min(60, ch.gain_raw))
                log(f"[{self.label}] ch{ch_index} gain set to {ch.gain_raw - 18:+d} dB")
                return [], self.value_lines(ch_index, key)
            if key == "AUDIO_MUTE":
                v = value.upper()
                ch.muted = (not ch.muted) if v == "TOGGLE" else v == "ON"
                log(f"[{self.label}] ch{ch_index} mute {'ON' if ch.muted else 'OFF'}")
                return [], self.value_lines(ch_index, key)
            if key == "CHAN_NAME":
                ch.name = value.strip("{} ")
                return [], self.value_lines(ch_index, key)
            if key == "FREQUENCY" and value.isdigit():
                ch.freq_khz = int(value)
                return [], self.value_lines(ch_index, key)
            self.errors_sent += 1
            return ["REP ERR"], []

        self.errors_sent += 1
        return ["REP ERR"], []

    # Network ---------------------------------------------------------------
    async def start(self):
        self.server = await asyncio.start_server(self.on_client, HOST, self.port)
        log(f"[{self.label}] Shure {self.model} '{self.device_name}' on tcp {HOST}:{self.port}")

    async def on_client(self, reader, writer):
        if time.time() < self.dropped_until:
            writer.close()
            return
        peer = writer.get_extra_info("peername")
        log(f"[{self.label}] Relay connected from {peer}")
        self.clients.add(writer)
        buffer = ""
        try:
            while True:
                data = await reader.read(4096)
                if not data:
                    break
                buffer += data.decode("ascii", "replace")
                while ">" in buffer:
                    head, _, buffer = buffer.partition(">")
                    start = head.rfind("<")
                    if start < 0:
                        continue
                    text = head[start + 1:].strip()
                    if not text:
                        continue
                    replies, broadcast = self.handle_command(text)
                    for line in replies:
                        writer.write(f"< {line} >".encode())
                    for line in broadcast or []:
                        self.broadcast(line)
                    await writer.drain()
        except (ConnectionError, asyncio.CancelledError):
            pass
        finally:
            self.clients.discard(writer)
            writer.close()
            log(f"[{self.label}] Relay disconnected")

    def broadcast(self, line):
        payload = f"< {line} >".encode()
        for w in list(self.clients):
            try:
                w.write(payload)
            except Exception:
                self.clients.discard(w)

    def push_keys(self, ch_index, keys):
        """Unprompted REP updates, as a receiver sends when a value changes."""
        for k in keys:
            for line in self.value_lines(ch_index, k) or []:
                self.broadcast(line)

    def drop(self, seconds):
        self.dropped_until = time.time() + seconds
        for w in list(self.clients):
            w.close()
        self.clients.clear()
        log(f"[{self.label}] off the network for {seconds}s")

    def battery_keys(self):
        return {"ulxd": ["BATT_CHARGE", "BATT_BARS", "BATT_RUN_TIME"],
                "axient": ["TX_BATT_CHARGE_PERCENT", "TX_BATT_BARS", "TX_BATT_MINS"],
                "slxd": ["TX_BATT_BARS", "TX_BATT_MINS"]}[self.family]

    def presence_keys(self):
        return {"ulxd": ["TX_TYPE", "RF_ANTENNA", "BATT_TYPE"] + self.battery_keys(),
                "axient": ["TX_MODEL", "CHAN_QUALITY", "TX_DEVICE_ID"] + self.battery_keys(),
                "slxd": ["TX_MODEL"] + self.battery_keys()}[self.family]

    async def tick_meters(self):
        while True:
            now = time.time()
            for ch in self.channels.values():
                if ch.meter_rate_ms > 0 and now >= ch.next_sample_at and self.clients:
                    self.broadcast(self.sample_line(ch))
                    ch.next_sample_at = now + ch.meter_rate_ms / 1000.0
            await asyncio.sleep(0.02)

    async def tick_battery(self):
        last_minutes = {i: c.battery_minutes() for i, c in self.channels.items()}
        while True:
            await asyncio.sleep(1)
            for i, ch in self.channels.items():
                if ch.tx_on and ch.drain_per_minute > 0:
                    ch.battery = max(0.0, ch.battery - ch.drain_per_minute / 60.0)
                minutes = ch.battery_minutes()
                if minutes != last_minutes[i]:
                    last_minutes[i] = minutes
                    if ch.tx_on:
                        self.push_keys(i, self.battery_keys())

    def status(self):
        rows = []
        for i, c in self.channels.items():
            rows.append(f"  ch{i} {c.name!r:12} {c.freq_khz / 1000:.3f} MHz tx={'on ' if c.tx_on else 'off'} "
                        f"batt={c.battery:5.1f}% fade={c.fade_db:.0f}dB gain={c.gain_raw - 18:+d} "
                        f"mute={'on' if c.muted else 'off'} int={'Y' if c.interference else 'n'} "
                        f"enc={'ERR' if c.encryption_error else 'ok'} lock={c.lock} meter={c.meter_rate_ms}ms")
        return (f"{self.label}: {self.model} tcp {self.port} clients={len(self.clients)} "
                f"cmds={self.commands_seen} errs={self.errors_sent}\n" + "\n".join(rows)
                + ("\n  rejected: " + ", ".join(f"{k} x{v}" for k, v in sorted(self.rejected.items(), key=lambda kv: -kv[1]))
                   if self.rejected else ""))


# ---------------------------------------------------------------------------
# Shure SBC charger
# ---------------------------------------------------------------------------

class ShureCharger:
    kind = "charger"

    def __init__(self, label, model, port, device_name, bays):
        self.label = label
        self.model = model
        self.port = port
        self.device_name = device_name
        # bay: dict(present, charge, health, cycles, state, error, temp)
        self.bays = bays
        self.clients = set()

    def bay_lines(self, n):
        b = self.bays[n]
        if not b["present"]:
            return [f"REP {n} BATT_DETECTED NO", f"REP {n} BATT_CHARGE 255", f"REP {n} BATT_STATE NO_BATTERY",
                    f"REP {n} BATT_TIME_TO_FULL 65535", f"REP {n} BATT_ERROR 000", f"REP {n} BATT_TEMP_C 255"]
        full = b["charge"] >= 100
        ttf = 65529 if full else int((100 - b["charge"]) * 1.8)
        state = b["state"] or ("FULL" if full else "CHARGING")
        return [f"REP {n} BATT_DETECTED YES", f"REP {n} BATT_CHARGE {int(b['charge']):03d}",
                f"REP {n} BATT_HEALTH {b['health']:03d}", f"REP {n} BATT_CYCLE {b['cycles']:05d}",
                f"REP {n} BATT_STATE {state}", f"REP {n} BATT_ERROR {b['error']:03d}",
                f"REP {n} BATT_TIME_TO_FULL {ttf:05d}", f"REP {n} BATT_TEMP_C {b['temp'] + 40:03d}"]

    def all_lines(self):
        lines = [f"REP 0 MODEL {{{self.model}}}", f"REP 0 DEVICE_ID {{{self.device_name}}}"]
        for n in sorted(self.bays):
            lines += self.bay_lines(n)
        return lines

    async def start(self):
        await asyncio.start_server(self.on_client, HOST, self.port)
        log(f"[{self.label}] Shure {self.model} charger '{self.device_name}' on tcp {HOST}:{self.port}")

    async def on_client(self, reader, writer):
        log(f"[{self.label}] Relay connected")
        self.clients.add(writer)
        buffer = ""
        try:
            while True:
                data = await reader.read(4096)
                if not data:
                    break
                buffer += data.decode("ascii", "replace")
                while ">" in buffer:
                    head, _, buffer = buffer.partition(">")
                    text = head[head.rfind("<") + 1:].strip().upper()
                    if text.startswith("GET 0 ALL") or text.startswith("GET 0"):
                        lines = self.all_lines()
                    elif text.startswith("GET "):
                        n = int(text.split()[1]) if text.split()[1].isdigit() else -1
                        lines = self.bay_lines(n) if n in self.bays else ["REP ERR"]
                    else:
                        lines = ["REP ERR"]
                    for line in lines:
                        writer.write(f"< {line} >".encode())
                    await writer.drain()
        except (ConnectionError, asyncio.CancelledError):
            pass
        finally:
            self.clients.discard(writer)
            writer.close()

    async def tick(self):
        while True:
            await asyncio.sleep(5)
            for n, b in self.bays.items():
                if b["present"] and b["charge"] < 100 and not b["state"] and b["error"] == 0:
                    b["charge"] = min(100, b["charge"] + 1)
                    for line in self.bay_lines(n):
                        for w in list(self.clients):
                            w.write(f"< {line} >".encode())

    def status(self):
        rows = [f"  bay{n} " + (f"{b['charge']:.0f}% {b['state'] or ''} err={b['error']}" if b["present"] else "empty")
                for n, b in sorted(self.bays.items())]
        return f"{self.label}: {self.model} tcp {self.port} clients={len(self.clients)}\n" + "\n".join(rows)


# ---------------------------------------------------------------------------
# Shure PSM1000 P10T transmitter
# ---------------------------------------------------------------------------

class P10TChannel:
    def __init__(self, index, name, freq_khz, rf_power_mw):
        self.index = index
        self.name = name
        self.freq_khz = freq_khz
        self.rf_power_mw = rf_power_mw
        self.rf_muted = False
        self.meter_rate_ms = 100
        self.next_sample_at = 0.0
        self.talk_phase = random.random() * 10

    def audio_level(self):
        """Raw AUDIO_IN_LVL_L/R value; real P10Ts reported roughly 300-1200 with a mix playing."""
        t = time.time() + self.talk_phase
        return int(300 + 900 * (math.sin(t * 0.8) + 1) / 2 * abs(math.sin(t * 6.0)) + random.uniform(0, 60))


class ShureP10T:
    """Answers like the real P10Ts did: REPORT instead of REP, a command counts only once
    its line ends (Relay sends CRLF), keys it doesn't have are silently ignored (no REP ERR),
    and each channel streams AUDIO_IN_LVL_L/R at its METER_RATE without being asked."""
    kind = "p10t"
    model = "P10T"

    def __init__(self, label, port, device_name, channel_specs):
        self.label = label
        self.port = port
        self.device_name = device_name
        self.channels = {i + 1: P10TChannel(i + 1, *spec) for i, spec in enumerate(channel_specs)}
        self.clients = set()
        self.commands_seen = 0
        self.ignored = {}  # command -> count silently ignored

    def value_lines(self, ch_index, key):
        if ch_index == 0:
            return [f"REPORT DEVICE_NAME {self.device_name}"] if key == "DEVICE_NAME" else None
        ch = self.channels.get(ch_index)
        if ch is None:
            return None
        n = ch_index
        return {
            "CHAN_NAME": [f"REPORT {n} CHAN_NAME {ch.name}"],
            "FREQUENCY": [f"REPORT {n} FREQUENCY {ch.freq_khz}"],
            "GROUP_CHAN": [f"REPORT {n} GROUP_CHAN --,--"],
            "RF_TX_LVL": [f"REPORT {n} RF_TX_LVL {ch.rf_power_mw}"],
            "RF_MUTE": [f"REPORT {n} RF_MUTE {1 if ch.rf_muted else 0}"],
            "AUDIO_IN_LVL": [f"REPORT {n} AUDIO_IN_LVL -6"],
            "AUDIO_IN_LINE_LVL": [f"REPORT {n} AUDIO_IN_LINE_LVL 1"],
            "AUDIO_TX_MODE": [f"REPORT {n} AUDIO_TX_MODE 3"],
            "METER_RATE": [f"REPORT {n} METER_RATE {ch.meter_rate_ms}"],
        }.get(key)

    def handle_line(self, line):
        """Replies for one complete command line, or [] when the P10T ignores it."""
        text = line.strip()
        if not (text.startswith("<") and text.endswith(">")):
            return []
        parts = text[1:-1].split()
        self.commands_seen += 1
        if len(parts) == 2 and parts[0].upper() == "GET":
            target, key = 0, parts[1].upper()
        elif len(parts) == 3 and parts[0].upper() == "GET" and parts[1].isdigit():
            target, key = int(parts[1]), parts[2].upper()
        else:
            label = " ".join(parts).upper()
            self.ignored[label] = self.ignored.get(label, 0) + 1
            return []
        lines = self.value_lines(target, key)
        if lines is None:
            label = " ".join(parts).upper()
            self.ignored[label] = self.ignored.get(label, 0) + 1
            return []
        return lines

    def push_keys(self, ch_index, keys):
        for k in keys:
            for line in self.value_lines(ch_index, k) or []:
                self.broadcast(line)

    def broadcast(self, line):
        payload = f"< {line} >".encode()
        for w in list(self.clients):
            try:
                w.write(payload)
            except Exception:
                self.clients.discard(w)

    async def start(self):
        await asyncio.start_server(self.on_client, HOST, self.port)
        log(f"[{self.label}] Shure P10T '{self.device_name}' on tcp {HOST}:{self.port}")

    async def on_client(self, reader, writer):
        log(f"[{self.label}] Relay connected")
        self.clients.add(writer)
        buffer = ""
        try:
            while True:
                data = await reader.read(4096)
                if not data:
                    break
                buffer += data.decode("ascii", "replace")
                while "\n" in buffer:
                    line, _, buffer = buffer.partition("\n")
                    for reply in self.handle_line(line):
                        writer.write(f"< {reply} >".encode())
                await writer.drain()
        except (ConnectionError, asyncio.CancelledError):
            pass
        finally:
            self.clients.discard(writer)
            writer.close()
            log(f"[{self.label}] Relay disconnected")

    async def tick(self):
        while True:
            now = time.time()
            for ch in self.channels.values():
                if ch.meter_rate_ms > 0 and now >= ch.next_sample_at and self.clients:
                    self.broadcast(f"REPORT {ch.index} AUDIO_IN_LVL_L {ch.audio_level()}")
                    self.broadcast(f"REPORT {ch.index} AUDIO_IN_LVL_R {ch.audio_level()}")
                    ch.next_sample_at = now + ch.meter_rate_ms / 1000.0
            await asyncio.sleep(0.02)

    def status(self):
        rows = [f"  ch{i} {c.name!r:12} {c.freq_khz / 1000:.3f} MHz rf={'MUTED' if c.rf_muted else 'on'} "
                f"{c.rf_power_mw}mW meter={c.meter_rate_ms}ms" for i, c in self.channels.items()]
        return (f"{self.label}: P10T tcp {self.port} clients={len(self.clients)} cmds={self.commands_seen}\n"
                + "\n".join(rows)
                + ("\n  ignored: " + ", ".join(f"{k} x{v}" for k, v in sorted(self.ignored.items(), key=lambda kv: -kv[1]))
                   if self.ignored else ""))


# ---------------------------------------------------------------------------
# Sennheiser (UDP)
# ---------------------------------------------------------------------------

class SennChannel:
    def __init__(self, index, name, freq_khz, battery):
        self.index = index
        self.name = name
        self.freq_khz = freq_khz
        self.battery = float(battery)
        self.tx_on = True
        self.fade = 0.0
        self.muted = False
        self.talk_phase = random.random() * 10

    def rsqi(self):
        if not self.tx_on:
            return 0
        return max(0, min(100, int(92 - self.fade + random.uniform(-4, 4))))

    def dbm(self):
        return (-55.0 - self.fade + random.uniform(-3, 3)) if self.tx_on else -110.0

    def audio_dbfs(self):
        if not self.tx_on or self.muted:
            return -60.0
        t = time.time() + self.talk_phase
        return -45.0 + 38.0 * ((math.sin(t * 0.7) + 1) / 2) * abs(math.sin(t * 9.0))


class SennheiserDevice(asyncio.DatagramProtocol):
    kind = "sennheiser"

    def __init__(self, label, model, port, device_name, channel_specs):
        self.label = label
        self.model = model          # "EW-DX EM 4 Dante", "EM 6000", "EW G4 500"
        self.port = port
        self.device_name = device_name
        self.channels = {i + 1: SennChannel(i + 1, *spec) for i, spec in enumerate(channel_specs)}
        self.transport = None
        self.subscriptions = []     # dicts: addr, tree, expires, interval, next_at
        self.mcp_push = {}          # addr -> (until, interval, next_at)
        self.packets_in = 0
        self.dropped_until = 0.0

    @property
    def protocol(self):
        if self.model.startswith("EW-DX"):
            return "ssc"
        if self.model.startswith("EM 6000"):
            return "d6000"
        return "mcp"

    async def start(self):
        loop = asyncio.get_running_loop()
        await loop.create_datagram_endpoint(lambda: self, local_addr=(HOST, self.port))
        log(f"[{self.label}] Sennheiser {self.model} '{self.device_name}' on udp {HOST}:{self.port}")

    def connection_made(self, transport):
        self.transport = transport

    def datagram_received(self, data, addr):
        self.packets_in += 1
        if time.time() < self.dropped_until:
            return
        if self.protocol == "mcp":
            self.handle_mcp(data.decode("utf-8", "replace"), addr)
            return
        try:
            msg = json.loads(data.decode("utf-8"))
        except ValueError:
            return
        osc = msg.get("osc", {}).get("state", {}) if isinstance(msg.get("osc"), dict) else {}
        subs = osc.get("subscribe") if isinstance(osc, dict) else None
        if isinstance(subs, list):
            for sub in subs:
                if not isinstance(sub, dict):
                    continue
                opts = sub.get("#", {}) or {}
                tree = {k: v for k, v in sub.items() if k != "#"}
                lifetime = float(opts.get("lifetime", 10))
                interval = max(0.1, float(opts.get("min", 200)) / 1000.0) if "mm" in tree or "m" in tree else 1.0
                self.subscriptions = [s for s in self.subscriptions
                                      if not (s["addr"] == addr and s["tree"] == tree)]
                self.subscriptions.append({"addr": addr, "tree": tree, "expires": time.time() + lifetime,
                                           "interval": max(interval, 0.2), "next_at": 0.0})
                self.send_json(self.fill(tree), addr)
        else:
            # A plain query: answer with the same tree, filled in.
            self.send_json(self.fill(msg), addr)

    def send_json(self, obj, addr):
        if obj and self.transport:
            self.transport.sendto(json.dumps(obj, separators=(",", ":")).encode(), addr)

    # Value tree ------------------------------------------------------------
    def value(self, path):
        """Current value for a slash path like 'rx1/name' or 'mates/tx2/battery/gauge'."""
        p = path.split("/")
        if self.protocol == "d6000" and p == ["mm"]:
            rows = []
            for ch in self.channels.values():
                rf = int(2 * ch.dbm() + 255)
                lqi = int(ch.rsqi() / 100 * 255)
                af = int(2 * (ch.audio_dbfs() + 128) - 1)
                rows.append([rf, rf - 6, 0, 0, 0, 0, lqi, af])
            return rows
        if p[0] == "m" and len(p) == 3:
            ch = self.channels.get(int(p[1][2:]))
            if not ch:
                return None
            return ch.rsqi() if p[2] == "rsqi" else (1 if ch.tx_on else 0)
        if p[0] == "mates" and len(p) >= 3:
            ch = self.channels.get(int(p[1][2:]))
            if not ch or not ch.tx_on:
                return None
            leaf = "/".join(p[2:])
            return {"name": ch.name, "battery/gauge": int(ch.battery),
                    "battery/lifetime": int(ch.battery * 6), "mute": ch.muted}.get(leaf)
        if p[0].startswith("rx") and len(p) >= 2:
            ch = self.channels.get(int(p[0][2:]))
            if not ch:
                return None
            leaf = "/".join(p[1:])
            return {
                "name": ch.name, "frequency": ch.freq_khz, "carrier": ch.freq_khz, "mute": ch.muted,
                "audio_mute": ch.muted, "warnings": [] if ch.tx_on else ["RfLow"],
                "active_warnings": [], "active_status": "OK" if ch.tx_on else "NoLink",
                "encryption": False, "active_bank_channel": [1, ch.index], "testtone": -60,
                "skx/name": ch.name if ch.tx_on else "", "skx/type": "SKM 6000" if ch.tx_on else "",
                "skx/battery": [int(ch.battery), int(ch.battery * 6)] if ch.tx_on else None,
                "skx/lowcut": 0, "skx/gain": 30, "skx/display": "name", "skx/capsule": "MD 9235",
                "skx/cable_emulation": 0, "skx/autolock": False,
            }.get(leaf)
        if p[0] == "audio" and len(p) == 3:
            return -20
        if p[0] == "device" and self.protocol == "ssc":
            # SSC's standard identity: what Relay's network scan asks a found device.
            return {"identity/product": self.model, "identity/vendor": "Sennheiser",
                    "identity/serial": f"SIM{self.port}", "name": self.device_name}.get("/".join(p[1:]))
        return None

    def fill(self, tree, prefix=""):
        out = {}
        for key, sub in tree.items():
            path = f"{prefix}{key}"
            if isinstance(sub, dict):
                filled = self.fill(sub, path + "/")
                if filled:
                    out[key] = filled
            else:
                out[key] = self.value(path)
        return out

    # MCP (EW G4) -------------------------------------------------------------
    def handle_mcp(self, text, addr):
        for line in text.replace("\r", "\n").split("\n"):
            parts = line.strip().split()
            if not parts:
                continue
            cmd = parts[0].lower()
            ch = self.channels[1]
            if cmd == "push" and len(parts) >= 3:
                until = time.time() + float(parts[1])
                self.mcp_push[addr] = [until, max(0.1, float(parts[2]) / 1000.0), 0.0]
            elif cmd == "name":
                self.send_line(f"Name {ch.name}", addr)
            elif cmd == "frequency":
                self.send_line(f"Frequency {ch.freq_khz}", addr)

    def send_line(self, line, addr):
        if self.transport:
            self.transport.sendto((line + "\r").encode(), addr)

    def mcp_lines(self):
        ch = self.channels[1]
        rf = ch.rsqi()
        af = max(0, int((ch.audio_dbfs() + 60) / 60 * 100))
        lines = [f"RF {rf} {1 if ch.tx_on else 0} 0", f"AF {af} {min(100, af + 8)} {1 if ch.muted else 0}"]
        if ch.tx_on:
            lines.append(f"BAT {int(ch.battery)}")
        return lines

    async def tick(self):
        while True:
            now = time.time()
            if now >= self.dropped_until:
                self.subscriptions = [s for s in self.subscriptions if s["expires"] > now]
                for s in self.subscriptions:
                    if now >= s["next_at"]:
                        s["next_at"] = now + s["interval"]
                        self.send_json(self.fill(s["tree"]), s["addr"])
                for addr, push in list(self.mcp_push.items()):
                    until, interval, next_at = push
                    if now > until:
                        del self.mcp_push[addr]
                    elif now >= next_at:
                        push[2] = now + interval
                        for line in self.mcp_lines():
                            self.send_line(line, addr)
            await asyncio.sleep(0.05)

    def drop(self, seconds):
        self.dropped_until = time.time() + seconds
        log(f"[{self.label}] off the network for {seconds}s")

    def status(self):
        rows = [f"  ch{i} {c.name!r:12} {c.freq_khz / 1000:.3f} MHz tx={'on ' if c.tx_on else 'off'} "
                f"batt={c.battery:5.1f}% fade={c.fade:.0f}" for i, c in self.channels.items()]
        return (f"{self.label}: {self.model} udp {self.port} subs={len(self.subscriptions)} "
                f"mcp_push={len(self.mcp_push)} packets_in={self.packets_in}\n" + "\n".join(rows))


# ---------------------------------------------------------------------------
# The rig
# ---------------------------------------------------------------------------

def build_rig(base_port):
    """Default rig: one of each receiver the owner uses, plus Sennheiser and a charger.
    Frequencies are spaced so the frequency check starts clean."""
    return {
        "ulxd": ShureReceiver("ulxd", "ULXD4Q", base_port + 1, "SIM ULXD", [
            ("Pastor", 554_250, 92), ("Worship 1", 556_125, 64), ("Worship 2", 558_375, 41), ("Host", 561_850, 18)]),
        "axient": ShureReceiver("axient", "AD4Q", base_port + 2, "SIM AD4Q", [
            ("Lead Vox", 572_100, 88), ("BGV 1", 573_900, 71), ("BGV 2", 576_300, 55), ("Spare", 579_650, 99)]),
        "slxd": ShureReceiver("slxd", "SLXD4D", base_port + 3, "SIM SLXD", [
            ("Lobby", 600_200, 77), ("Kids", 603_725, 33)]),
        "iem": ShureP10T("iem", base_port + 4, "SIM P10T", [("Drums", 559_350, 50), ("Bass", 562_325, 100)]),
        "charger": ShureCharger("charger", "SBC240", base_port + 11, "SIM Charger", {
            1: dict(present=True, charge=100, health=97, cycles=112, state=None, error=0, temp=24),
            2: dict(present=True, charge=63, health=91, cycles=240, state=None, error=0, temp=29),
        }),
        "ewdx": SennheiserDevice("ewdx", "EW-DX EM 4 Dante", base_port + 21, "SIM EW-DX", [
            ("Choir L", 520_300, 85), ("Choir R", 522_700, 60), ("Drama 1", 525_650, 44), ("Drama 2", 527_900, 21)]),
        "d6000": SennheiserDevice("d6000", "EM 6000", base_port + 22, "SIM EM6000", [
            ("Guest", 610_500, 90), ("Panel", 612_900, 50)]),
        "g4": SennheiserDevice("g4", "EW G4 500", base_port + 23, "SIM G4", [
            ("Podium", 518_200, 70)]),
    }


def relay_devices(rig):
    """external_devices_v1 entries (ExternalDevicesStore.Snapshot) for the rig."""
    devices = []
    for label, dev in rig.items():
        if dev.kind in ("shure", "p10t"):
            devices.append({"id": str(uuid.uuid5(uuid.NAMESPACE_URL, f"relay-sim-{label}")).upper(),
                            "name": dev.device_name, "kind": "shureWireless", "host": HOST, "port": dev.port,
                            "shureModelIdentifier": dev.model, "isEnabled": True})
        elif dev.kind == "sennheiser":
            devices.append({"id": str(uuid.uuid5(uuid.NAMESPACE_URL, f"relay-sim-{label}")).upper(),
                            "name": dev.device_name, "kind": "sennheiserWireless", "host": HOST, "port": dev.port,
                            "sennheiserModelIdentifier": dev.model, "isEnabled": True})
    return {"devices": devices}


# ---------------------------------------------------------------------------
# Control commands and scenarios
# ---------------------------------------------------------------------------

HELP = """commands (dev = ulxd, axient, slxd, iem, ewdx, d6000, g4, charger; ch = channel number):
  status                      every device and channel
  tx <dev> <ch> on|off        transmitter on or off (iem: RF on the air or RF-muted)
  batt <dev> <ch> <percent>   set battery
  drain <dev> <ch> <pct/min>  battery drain per real minute (0 stops)
  fade <dev> <ch> <dB>        extra RF loss (0 = normal, 40 = edge of range)
  int <dev> <ch> on|off       interference detected (Shure)
  enc <dev> <ch> on|off       encryption mismatch (Shure)
  lock <dev> <ch> none|menu|power|all
  freq <dev> <ch> <kHz>       frequency, e.g. 556125
  name <dev> <ch> <name>
  mute <dev> <ch> on|off
  drop <dev> <seconds>        receiver leaves the network
  bay <ch> <percent>|empty|hot|error   charger bay
  scenario <name>             show, conflicts, lowbatt, rf, chaos
"""


def apply_command(rig, line):
    p = line.split()
    if not p:
        return ""
    cmd = p[0].lower()
    try:
        if cmd == "help":
            return HELP
        if cmd == "status":
            return "\n".join(d.status() for d in rig.values())
        if cmd == "scenario":
            asyncio.get_running_loop().create_task(run_scenario(rig, p[1]))
            return f"scenario {p[1]} started"
        if cmd == "bay":
            charger = rig["charger"]
            bay = charger.bays[int(p[1])]
            v = p[2].lower()
            if v == "empty":
                bay.update(present=False)
            elif v == "hot":
                bay.update(present=True, state="HOT", temp=48)
            elif v == "error":
                bay.update(present=True, error=3)
            else:
                bay.update(present=True, charge=float(v), state=None, error=0, temp=26)
            return "ok"
        dev = rig[p[1]]
        if cmd == "drop":
            dev.drop(float(p[2]))
            return "ok"
        ch = dev.channels[int(p[2])]
        arg = " ".join(p[3:])
        if dev.kind == "p10t":
            if cmd == "tx":
                ch.rf_muted = arg.lower() != "on"
                dev.push_keys(ch.index, ["RF_MUTE"])
            elif cmd == "freq":
                ch.freq_khz = int(arg)
                dev.push_keys(ch.index, ["FREQUENCY"])
            elif cmd == "name":
                ch.name = arg
                dev.push_keys(ch.index, ["CHAN_NAME"])
            else:
                return f"{cmd!r} doesn't apply to a P10T (tx, freq, name do)"
            return "ok"
        is_shure = dev.kind == "shure"
        if cmd == "tx":
            ch.tx_on = arg.lower() == "on"
            if is_shure:
                dev.push_keys(ch.index, dev.presence_keys())
        elif cmd == "batt":
            ch.battery = float(arg)
            if is_shure:
                dev.push_keys(ch.index, dev.battery_keys())
        elif cmd == "drain":
            ch.drain_per_minute = float(arg)
        elif cmd == "fade":
            if is_shure:
                ch.fade_db = float(arg)
            else:
                ch.fade = float(arg)
        elif cmd == "int":
            ch.interference = arg.lower() == "on"
            dev.push_keys(ch.index, ["RF_INT_DET", "INTERFERENCE_STATUS"])
        elif cmd == "enc":
            ch.encryption_error = arg.lower() == "on"
            dev.push_keys(ch.index, ["ENCRYPTION_WARNING", "ENCRYPTION_STATUS"])
        elif cmd == "lock":
            ch.lock = arg.upper()
            dev.push_keys(ch.index, ["TX_LOCK", "TX_MENU_LOCK", "TX_PWR_LOCK"])
        elif cmd == "freq":
            ch.freq_khz = int(arg)
            if is_shure:
                dev.push_keys(ch.index, ["FREQUENCY"])
        elif cmd == "name":
            ch.name = arg
            if is_shure:
                dev.push_keys(ch.index, ["CHAN_NAME"])
        elif cmd == "mute":
            ch.muted = arg.lower() == "on"
            if is_shure:
                dev.push_keys(ch.index, ["AUDIO_MUTE"])
        else:
            return f"unknown command {cmd!r}; send help"
        return "ok"
    except (KeyError, IndexError, ValueError) as e:
        return f"error: {e!r}; send help"


SCENARIOS = {
    # (seconds after start, command)
    "show": [
        (0, "tx axient 4 off"), (0, "tx slxd 2 off"), (0, "drain ulxd 4 6"),
        (20, "batt ulxd 3 12"), (35, "fade axient 2 38"), (50, "int ulxd 2 on"),
        (65, "enc axient 3 on"), (80, "tx axient 4 on"), (95, "drop slxd 25"),
        (110, "fade axient 2 0"), (115, "int ulxd 2 off"), (120, "enc axient 3 off"),
        (130, "tx ewdx 3 off"), (140, "bay 2 hot"), (155, "bay 1 empty"),
    ],
    "conflicts": [
        # Too close: two channels 150 kHz apart. Intermod: 2*572.100 - 573.900 = 570.300.
        (0, "freq ulxd 2 554400"), (0, "freq slxd 1 570300"),
    ],
    "lowbatt": [(0, "batt ulxd 1 9"), (0, "batt axient 1 4"), (0, "batt ewdx 2 6"), (0, "drain ulxd 2 30")],
    "rf": [(0, "fade ulxd 1 45"), (0, "fade axient 1 50"), (0, "fade ewdx 1 60"), (0, "fade d6000 1 50")],
    "chaos": [],
}


async def run_scenario(rig, name):
    if name == "chaos":
        log("scenario chaos: random events every 3 s (Ctrl-C to stop)")
        shure = [d for d in rig.values() if d.kind == "shure"]
        while True:
            d = random.choice(shure)
            ch = random.choice(list(d.channels))
            cmd = random.choice([f"tx {d.label} {ch} {random.choice(['on', 'off'])}",
                                 f"batt {d.label} {ch} {random.randint(1, 100)}",
                                 f"fade {d.label} {ch} {random.choice([0, 0, 20, 45])}",
                                 f"int {d.label} {ch} {random.choice(['on', 'off', 'off'])}",
                                 f"drop {d.label} {random.randint(3, 15)}"])
            log(f"chaos: {cmd} -> {apply_command(rig, cmd)}")
            await asyncio.sleep(3)
    steps = SCENARIOS.get(name)
    if steps is None:
        log(f"no scenario {name!r}")
        return
    log(f"scenario {name} started")
    start = time.time()
    for at, cmd in steps:
        await asyncio.sleep(max(0, start + at - time.time()))
        log(f"scenario {name} +{at}s: {cmd} -> {apply_command(rig, cmd)}")
    log(f"scenario {name} finished")


async def control_server(rig, port):
    async def on_client(reader, writer):
        try:
            while True:
                line = await reader.readline()
                if not line:
                    break
                reply = apply_command(rig, line.decode().strip())
                writer.write((reply + "\n").encode())
                await writer.drain()
        except ConnectionError:
            pass
        finally:
            writer.close()

    await asyncio.start_server(on_client, HOST, port)
    log(f"control port tcp {HOST}:{port} (send 'help')")


def announce_bonjour(rig):
    """Announce each SSC device as _ssc._udp, as a real EW-DX does, so Relay's network
    scan finds it. Uses macOS's dns-sd on its local-only interface (-lo), with a
    made-up host name that resolves to 127.0.0.1, so the announcement never leaves
    this Mac."""
    dns_sd = shutil.which("dns-sd")
    if not dns_sd:
        log("dns-sd not found; --bonjour needs macOS")
        return []
    procs = []
    for dev in rig.values():
        if dev.kind != "sennheiser" or dev.protocol != "ssc":
            continue
        host = f"relay-sim-{dev.label}.local"
        procs.append(subprocess.Popen(
            [dns_sd, "-lo", "-P", dev.device_name, "_ssc._udp", "local", str(dev.port), host, HOST],
            stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL))
        log(f"[{dev.label}] announcing '{dev.device_name}' as _ssc._udp on {host} ({HOST}:{dev.port})")

    def stop_announcing(*_):
        for proc in procs:
            if proc.poll() is None:
                proc.terminate()
    atexit.register(stop_announcing)
    # A plain kill skips atexit; stop the announcements first, then exit.
    signal.signal(signal.SIGTERM, lambda *_: (stop_announcing(), os._exit(0)))
    return procs


async def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--base-port", type=int, default=23200,
                    help="receivers listen on base+1.. (Shure), base+11 (charger), base+21.. (Sennheiser)")
    ap.add_argument("--control-port", type=int, default=47999)
    ap.add_argument("--scenario", help="run a scenario at start: " + ", ".join(SCENARIOS))
    ap.add_argument("--drain", type=float, default=0.0, help="battery drain for every transmitter, %% per minute")
    ap.add_argument("--print-devices", action="store_true",
                    help="print the Relay external_devices_v1 JSON for this rig and exit")
    ap.add_argument("--bonjour", action="store_true",
                    help="announce the EW-DX as _ssc._udp so Relay's network scan finds it")
    args = ap.parse_args()

    rig = build_rig(args.base_port)
    if args.print_devices:
        print(json.dumps(relay_devices(rig), indent=2))
        return
    for dev in rig.values():
        for ch in getattr(dev, "channels", {}).values():
            if hasattr(ch, "drain_per_minute"):
                ch.drain_per_minute = args.drain
    tasks = []
    for dev in rig.values():
        await dev.start()
        if dev.kind == "shure":
            tasks += [dev.tick_meters(), dev.tick_battery()]
        else:
            tasks.append(dev.tick())
    await control_server(rig, args.control_port)
    if args.bonjour:
        announce_bonjour(rig)
    if args.scenario:
        tasks.append(run_scenario(rig, args.scenario))
    await asyncio.gather(*tasks)


if __name__ == "__main__":
    try:
        asyncio.run(main())
    except KeyboardInterrupt:
        sys.exit(0)
