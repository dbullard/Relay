#!/usr/bin/env python3
"""Turns the wireless simulator's device list into the sample devices the Learn Relay clips use.

Reads `relay_wireless_sim.py --print-devices` on stdin and writes the same JSON shape with a
few receivers kept and renamed so they read as sample content in the clips (ui-rules W1):
"SIM ULXD" becomes "Sample ULX-D", and so on.

    python3 relay_wireless_sim.py --print-devices | python3 sample_devices.py
"""
import json
import sys

# Simulator name -> name shown in the clips. Receivers not listed are left out.
KEEP = {
    "SIM ULXD": "Sample ULX-D",
    "SIM AD4Q": "Sample Axient",
    "SIM EW-DX": "Sample EW-DX",
}


def main() -> None:
    data = json.load(sys.stdin)
    devices = []
    for device in data.get("devices", []):
        name = device.get("name")
        if name in KEEP:
            device["name"] = KEEP[name]
            devices.append(device)
    data["devices"] = devices
    json.dump(data, sys.stdout, indent=2)
    sys.stdout.write("\n")


if __name__ == "__main__":
    main()
