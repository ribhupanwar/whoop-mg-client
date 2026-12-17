"""Owner-run, bounded live R20 capture. No persistent config or history writes.

Reference: OpenHoop docs/provenance.md and packages/core/src/rawStreams.ts,
openwhoop docs/whoop-sensor-replication.md. The only new sensor control is
TOGGLE_OPTICAL_MODE (108), revision 1 boolean on/off. Physical emission on
50.44.1.0 must still be confirmed. Run from the STRAP repository root.
"""
import argparse
import asyncio
from pathlib import Path
import sys
import time

sys.path.insert(0, str(Path.cwd()))
from whoop.constants import build_command
from whoop.framing import build_frame, GEN5_PROFILE
from whoop.gatt import GEN5
from whoop.windows_bridge import (
    BridgeState, PrivateJsonlWriter, WhoopWindowsBridgeSession,
    _find_whoop_target, resolve_non_clobber_out_path,
)

OPTICAL_SWITCH = 108


class OpticalCaptureState(BridgeState):
    def __init__(self, **kwargs):
        super().__init__(**kwargs)
        self.optical_frames = 0
        self.optical_layout_matches = 0

    def _handle_inner(self, uuid_lower, char_key, inner, t):
        if uuid_lower != GEN5.data.lower() or inner[:2] != b"\x2b\x14":
            return super()._handle_inner(uuid_lower, char_key, inner, t)
        self.optical_frames += 1
        self.parsed_packet_types["0x2B"] += 1
        self.parsed_payload_lengths[len(inner)] += 1
        self.parsed_inner_groups[f"{char_key}|0x2B|live_v20|len={len(inner)}"] += 1
        self._write({"type": "frame", "t": t, "frame": {
            "t": t, "uuid": uuid_lower, "char": char_key,
            "packet_type": 43, "seq": 20, "len": len(inner),
            "inner": inner.hex(),
        }})
        # Exact length and declared capacities only; no inferred calibration.
        if len(inner) == 2128 and all(inner[18 + 422*i] <= 50 for i in range(5)):
            self.optical_layout_matches += 1


async def switch_optical(session, enabled):
    """One fixed opcode and boolean payload. No arbitrary command interface."""
    seq = session._next_seq()
    body = b"\x01\x01" if enabled else b"\x01\x00"
    frame = build_frame(build_command(OPTICAL_SWITCH, body=body, seq=seq), GEN5_PROFILE)
    waiter = session.state.ack_tracker.expect(OPTICAL_SWITCH, seq)
    session.state.record_command_tx(OPTICAL_SWITCH, seq, frame)
    try:
        await asyncio.wait_for(
            session.client.write_gatt_char(GEN5.cmd_to, frame, response=True),
            timeout=8,
        )
        ack = await asyncio.wait_for(waiter, timeout=8)
        ok = ack.opcode == OPTICAL_SWITCH and ack.origin_seq == seq and ack.is_success
        session.state.marker("optical_switch", enabled=enabled, accepted=ok,
                             result=ack.result_name, origin=ack.origin_seq, seq=seq)
        return ok
    except Exception as exc:
        session.state.marker("optical_switch", enabled=enabled, accepted=False,
                             error=type(exc).__name__, seq=seq)
        return False
    finally:
        session.state.ack_tracker.cancel(waiter)


async def capture(args):
    from bleak import BleakClient

    path = resolve_non_clobber_out_path(Path(args.out))
    writer = PrivateJsonlWriter(path)
    state = OpticalCaptureState(writer=writer)
    session = None
    attempted_on = False
    accepted = False
    stopped = False
    try:
        target = await _find_whoop_target(15, name_filter=args.name)
        async with BleakClient(target, timeout=30) as client:
            session = WhoopWindowsBridgeSession(client, state, ack_timeout=8, verbose=True)
            try:
                hello = await session.initialize()
                if hello is None or not hello.is_success:
                    raise RuntimeError("CLIENT_HELLO not accepted")
                if GEN5.data not in session.subscribed_uuids:
                    raise RuntimeError("No data notification subscription")
                attempted_on = True
                accepted = await switch_optical(session, True)
                if not accepted:
                    print("Optical ON not confirmed; no retry or further mode changes.")
                else:
                    deadline = time.monotonic() + args.seconds
                    while client.is_connected and time.monotonic() < deadline:
                        await asyncio.sleep(min(3, max(0, deadline - time.monotonic())))
                        print(f"R20 frames: {state.optical_frames}; exact shape: {state.optical_layout_matches}")
            finally:
                # Even a timed-out ON may have reached firmware.
                if attempted_on:
                    if client.is_connected:
                        stopped = await switch_optical(session, False)
                    state.marker("optical_capture_end", frames=state.optical_frames,
                                 layout_matches=state.optical_layout_matches,
                                 on_ack=accepted, off_ack=stopped)
                    print(f"Optical OFF confirmed: {stopped}")
                    if not stopped:
                        print("WARNING: OFF not confirmed; reconnect using normal official controls.")
                await session.cleanup()
    finally:
        writer.close()
        print(f"Saved: {path}")
    return 0 if accepted and stopped and state.optical_layout_matches else 2


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("--name", required=True)
    p.add_argument("--seconds", type=int, default=90, choices=range(15, 121))
    p.add_argument("--out", required=True)
    p.add_argument("--capture-optical", action="store_true", required=True)
    args = p.parse_args()
    return asyncio.run(capture(args))


if __name__ == "__main__":
    raise SystemExit(main())
