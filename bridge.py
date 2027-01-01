"""Windows-compatible WHOOP 5.0 / MG BLE research bridge (Bleak CLI).

A host must run this with a physically connected band. An AI agent cannot read
Bluetooth signals directly; this tool is the bridge that does, on a real host.

What it does:
  1. Discover the owner's own WHOOP band (service-filtered, anonymous fallback).
  2. Connect (bounded retry; WinRT needs the strap advertising at connect time).
  3. Subscribe to the verified notify characteristics.
  4. Capture raw notifications with monotonic + wall-clock timestamps, preserving
     original bytes before any decoding.
  5. Decode verified live + archived layouts locally; track CRC/framing/loss.
  6. Export privacy-safe JSONL + a summary. No cloud, no network endpoint.

Keep Bluetooth OFF on your phone. BLE is one-central: the official WHOOP app
must be disconnected or the band will not advertise to this machine.

Examples:
  python bridge.py --seconds 30 --out capture.jsonl
  python bridge.py --address AA:BB:CC:DD:EE:FF --raw --seconds 60
  python bridge.py --hello            # send CLIENT_HELLO after subscribe
"""

from __future__ import annotations

import argparse
import asyncio
import json
from pathlib import Path

from bleak import BleakClient, BleakScanner
from bleak.exc import BleakError

from whoop.bridge import CaptureBridge, run_capture
from whoop.constants import Command
from whoop.gatt import GEN4, GEN5, profile_for_service

TARGET_UUIDS = [GEN5.service, GEN4.service]


class BleakLink:
    """Adapter exposing the whoop.bridge.Link protocol over BleakClient."""

    def __init__(self, address: str, timeout: float = 45.0) -> None:
        self.address = address
        self.timeout = timeout
        self.client: BleakClient | None = None

    async def connect(self) -> None:
        last: Exception | None = None
        for attempt in range(1, 4):
            device = await BleakScanner.find_device_by_address(self.address, timeout=20.0)
            target = device if device is not None else self.address
            client = BleakClient(target, timeout=self.timeout)
            try:
                await client.connect()
            except (TimeoutError, BleakError) as exc:
                last = exc
                try:
                    await client.disconnect()
                except Exception:
                    pass
                await asyncio.sleep(2.0)
                continue
            self.client = client
            return
        raise RuntimeError(f"could not connect to {self.address} after 3 attempts") from last

    async def disconnect(self) -> None:
        if self.client is not None:
            await self.client.disconnect()

    async def start_notify(self, uuid: str, handler) -> None:
        assert self.client is not None

        def cb(_char, data: bytearray) -> None:
            handler(uuid, bytes(data))

        await self.client.start_notify(uuid, cb)

    async def stop_notify(self, uuid: str) -> None:
        if self.client is not None:
            await self.client.stop_notify(uuid)

    async def write(self, uuid: str, data: bytes, response: bool) -> None:
        assert self.client is not None
        await self.client.write_gatt_char(uuid, data, response=response)


async def find_band(timeout: float, address: str | None, name: str | None) -> str:
    if address:
        return address
    print(f"Scanning {timeout:.0f}s for a WHOOP band...")
    devices = await BleakScanner.discover(timeout=timeout, return_adv=True)
    if name:
        for dev, adv in devices.values():
            candidate = (dev.name or adv.local_name or "").strip()
            if name.lower() in candidate.lower():
                print(f"  found {candidate!r} at {dev.address}")
                return dev.address
        raise RuntimeError(f"No band named {name!r}. Turn off Bluetooth on your phone.")
    for dev, adv in devices.values():
        if "whoop" in (dev.name or "").lower():
            print(f"  found {dev.name!r} at {dev.address}")
            return dev.address
    for dev, adv in devices.values():
        for uuid in adv.service_uuids:
            if profile_for_service(uuid):
                print(f"  found by service UUID at {dev.address}")
                return dev.address
    raise RuntimeError("No WHOOP band found. Turn Bluetooth off on your phone and retry.")


async def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--address", help="connect directly, skip scanning")
    parser.add_argument("--name", help="pick the band whose name contains this text")
    parser.add_argument("--scan-timeout", type=float, default=15.0)
    parser.add_argument("--seconds", type=float, default=30.0, help="bounded capture window")
    parser.add_argument("--out", default="bridge_capture.jsonl", help="JSONL output path")
    parser.add_argument("--raw", action="store_true", help="log every raw notification chunk")
    parser.add_argument("--no-decode", action="store_true", help="capture only, skip decoders")
    parser.add_argument("--hello", action="store_true", help="send CLIENT_HELLO after subscribe")
    args = parser.parse_args()

    address = await find_band(args.scan_timeout, args.address, args.name)
    print(f"\nConnecting to {address} ...")
    link = BleakLink(address)
    bridge = CaptureBridge(
        link,
        Path(args.out),
        raw_capture=args.raw,
        decode=not args.no_decode,
    )

    def on_ready() -> None:
        print("Subscribed. Capturing for "
              f"{args.seconds:.0f}s -> {args.out}")
        if args.hello:
            print("Sending CLIENT_HELLO (0x91) ...")
            asyncio.get_running_loop().create_task(
                bridge.send(Command.HELLO_GEN5, b"\x01")
            )

    try:
        summary = await run_capture(bridge, seconds=args.seconds, on_ready=on_ready)
    except Exception as exc:
        print(f"\nBLOCKED: {type(exc).__name__}: {exc}")
        print("The proprietary fd4b service requires a bonded link. Pair the strap")
        print("in Windows Settings > Bluetooth & devices, then re-run.")
        return 2

    print("\n=== Capture summary ===")
    print(json.dumps(summary, indent=2))
    print(f"\nJSONL -> {args.out}")
    return 0


if __name__ == "__main__":
    raise SystemExit(asyncio.run(main()))