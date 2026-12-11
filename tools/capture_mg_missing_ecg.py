"""Bounded owner-run MG R16/R17 waveform acquisition, not medical assessment.

Reference contract: https://github.com/ryanbr/noop/blob/main/docs/PROTOCOL_ECG.md
No history pull/trim, persistent feature flags, firmware update, or save gates.
Requires exclusive PC use of an MG strap, not WHOOP 5.0.
"""
import argparse
import asyncio
from collections import Counter
from pathlib import Path
import sys
import time

sys.path.insert(0, str(Path.cwd()))
from whoop.constants import build_command
from whoop.framing import build_frame, GEN5_PROFILE
from whoop.gatt import GEN5
from whoop.records import decode_r16, decode_r17
from whoop.windows_bridge import (
    BridgeState, PrivateJsonlWriter, WhoopWindowsBridgeSession,
    _find_whoop_target, resolve_non_clobber_out_path,
)

# Revision-1 contracts; no arbitrary opcode or payload interface.
MG_CONTROLS = {123: (1, 2), 124: (1, 2), 126: (0, 1), 139: (0, 1)}


def control_frame(opcode, argument, seq):
    if argument not in MG_CONTROLS.get(opcode, ()):
        raise ValueError("Not an allowed MG waveform command")
    return build_frame(build_command(opcode, body=bytes((1, argument)), seq=seq), GEN5_PROFILE)


def strict_record(inner):
    if len(inner) < 2 or inner[0] != 43:
        return None
    if inner[1] == 16 and len(inner) == 1572 and inner[1571] == 0:
        return decode_r16(inner)
    if inner[1] == 17 and len(inner) == 228 and inner[226:228] == b"\x00\x00":
        return decode_r17(inner)
    return None


class WaveformState(BridgeState):
    def __init__(self, **kwargs):
        super().__init__(**kwargs)
        self.waveform_counts = Counter()
        self.sample_counts = Counter()

    def _handle_inner(self, uuid_lower, char_key, inner, t):
        if uuid_lower != GEN5.data.lower() or len(inner) < 2 or inner[0] != 43 or inner[1] not in (16, 17):
            return super()._handle_inner(uuid_lower, char_key, inner, t)
        rev = inner[1]
        self.parsed_packet_types["0x2B"] += 1
        self.parsed_payload_lengths[len(inner)] += 1
        self.parsed_inner_groups[f"{char_key}|0x2B|live_r{rev}|len={len(inner)}"] += 1
        self._write({"type": "frame", "t": t, "frame": {
            "t": t, "uuid": uuid_lower, "char": char_key, "packet_type": 43,
            "seq": rev, "len": len(inner), "inner": inner.hex(),
        }})
        record = strict_record(inner)
        if record is None:
            self.waveform_counts[f"r{rev}_invalid"] += 1
            return
        count = len(record.samples)
        codes = tuple(sample.code for sample in record.samples) if rev == 16 else record.samples
        shape = "empty" if not codes else ("varying" if any(code != codes[0] for code in codes) else "flatline")
        self.waveform_counts[f"r{rev}_{shape}"] += 1
        self.sample_counts[f"r{rev}"] += count
        self._write({"type": "decoded", "kind": f"live_r{rev}",
                     "sample_count": count, "signal_shape": shape, "t": t})


async def control(session, opcode, argument):
    seq = session._next_seq()
    frame = control_frame(opcode, argument, seq)
    waiter = session.state.ack_tracker.expect(opcode, seq)
    session.state.record_command_tx(opcode, seq, frame)
    try:
        await asyncio.wait_for(session.client.write_gatt_char(GEN5.cmd_to, frame, response=True), 8)
        ack = await asyncio.wait_for(waiter, 8)
        ok = ack.opcode == opcode and ack.origin_seq == seq and ack.is_success
        session.state.marker("mg_control", opcode=opcode, argument=argument,
                             seq=seq, origin=ack.origin_seq, accepted=ok,
                             result=ack.result_name)
        print(f"Command {opcode} argument {argument}: {ack.result_name} correlated={ok}")
        return ok
    except Exception as exc:
        session.state.marker("mg_control", opcode=opcode, argument=argument,
                             seq=seq, accepted=False, error=type(exc).__name__)
        return False
    finally:
        session.state.ack_tracker.cancel(waiter)


async def capture(args):
    from bleak import BleakClient
    path = resolve_non_clobber_out_path(Path(args.out))
    writer = PrivateJsonlWriter(path)
    state = WaveformState(writer=writer)
    started = False
    attempted = []
    cleanup_ok = True
    try:
        target = await _find_whoop_target(15, name_filter=args.name)
        async with BleakClient(target, timeout=30) as client:
            session = WhoopWindowsBridgeSession(client, state, ack_timeout=8, verbose=True)
            try:
                # Verify MG before issuing any ECG-specific control.
                dis = await session.read_device_info()
                if str(dis.get("model", "")).strip().upper() != "MG":
                    raise RuntimeError("Device Information Service does not attest MG; no ECG controls sent")
                hello = await session.initialize()
                if hello is None or not hello.is_success or GEN5.data not in session.subscribed_uuids:
                    raise RuntimeError("Handshake or data subscription not confirmed")
                wrist = 2 if args.wrist == "left" else 1
                if not await control(session, 123, wrist):
                    raise RuntimeError("Wrist selection refused or unconfirmed")
                # Explicitly enable only live raw and filtered routes.
                for opcode in (139, 126):
                    attempted.append((opcode, 0))
                    if not await control(session, opcode, 1):
                        raise RuntimeError(f"Output gate {opcode} not confirmed")
                attempted.append((124, 1))  # stop even if start times out
                if not await control(session, 124, 2):
                    raise RuntimeError("Generation start not confirmed")
                started = True
                print("Hold the MG clasp electrodes as for a normal ECG recording.")
                deadline = time.monotonic() + args.seconds
                while client.is_connected and time.monotonic() < deadline:
                    await asyncio.sleep(min(3, max(0, deadline - time.monotonic())))
                    print(dict(state.waveform_counts), dict(state.sample_counts))
            finally:
                # Stop generation first, then disable attempted live gates.
                # Never retry START or infer successful cleanup from disconnect.
                for opcode, argument in reversed(attempted):
                    ok = bool(client.is_connected) and await control(session, opcode, argument)
                    cleanup_ok = cleanup_ok and ok
                state.marker("mg_waveform_end", start_ack=started, cleanup_acks=cleanup_ok,
                             frames=dict(state.waveform_counts), samples=dict(state.sample_counts))
                if not cleanup_ok:
                    print("WARNING: cleanup unconfirmed. Reconcile ECG session using normal device controls.")
                await session.cleanup()
    finally:
        writer.close()
        print(f"Saved: {path}")
    print(dict(state.waveform_counts), dict(state.sample_counts))
    # Success here means both routes contained changing wire codes, not a
    # medically valid ECG. Empty or flatline blocks are insufficient.
    return 0 if started and cleanup_ok and state.waveform_counts["r16_varying"] and state.waveform_counts["r17_varying"] else 2


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("--name", required=True)
    p.add_argument("--wrist", choices=("left", "right"), required=True)
    p.add_argument("--seconds", type=int, default=60, choices=range(30, 91))
    p.add_argument("--out", required=True)
    p.add_argument("--capture-ecg", action="store_true", required=True)
    return asyncio.run(capture(p.parse_args()))


if __name__ == "__main__":
    raise SystemExit(main())
