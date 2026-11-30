#!/usr/bin/env python3
"""Select an available watchOS runtime and Apple Watch device type for CI.

Prints two lines (runtime identifier, device type identifier) only when both
are available. The workflow may then create a simulator with simctl.
"""
import json
import re
import sys


def select(runtime_path: str, device_path: str) -> None:
    with open(runtime_path, encoding="utf-8") as stream:
        runtimes = json.load(stream).get("runtimes", [])
    with open(device_path, encoding="utf-8") as stream:
        device_types = json.load(stream).get("devicetypes", [])

    available = [
        runtime for runtime in runtimes
        if runtime.get("isAvailable")
        and "watchOS" in runtime.get("identifier", "")
    ]
    watches = [
        device for device in device_types
        if "Apple Watch" in device.get("name", "")
    ]
    if not available or not watches:
        return

    def version(runtime: dict) -> tuple[int, ...]:
        return tuple(int(part) for part in re.findall(r"\d+", runtime.get("version", "0")))

    runtime = max(available, key=version)
    print(runtime["identifier"])
    print(watches[0]["identifier"])


if __name__ == "__main__":
    if len(sys.argv) != 3:
        raise SystemExit("usage: select_watch_simulator.py runtimes.json device-types.json")
    select(sys.argv[1], sys.argv[2])
