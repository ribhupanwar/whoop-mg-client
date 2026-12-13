"""Research-only bounded optical AFE probe for WHOOP 5.0 WG50.

0x3F [01] is reported on OTHER firmware, NOT verified on WG50 50.43.1.0.
Requires an explicit command-line opt-in; does not modify production allowlists.
Always attempts 0x52 [01] stop, then disconnects. No opcode sweeping.
"""
from __future__ import annotations

import argparse
import asyncio
import contextlib
import sys
from pathlib import Path

_REPO_ROOT = Path(__file__).resolve().parents[2]
if str(_REPO_ROOT) not in sys.path:
    sys.path.insert(0, str(_REPO_ROOT))

from whoop.constants import build_command
from whoop.framing import GEN5_PROFILE, build_frame
from whoop.gatt import GEN5
from whoop.windows_bridge import (
    BridgeState, PrivateJsonlWriter, WhoopWindowsBridgeSession,
    _find_whoop_target, _select_write_response,
    CMD_STOP_RAW_DATA,
)

AFE_OPCODE = 0x3F
AFE_BODY = b"\x01"


async def experimental_afe_ack(session: WhoopWindowsBridgeSession):
    """Send only the explicitly approved research opcode; await correlated ACK."""
    opcode = AFE_OPCODE
    seq = session._next_seq()
    inner = build_command(opcode, body=AFE_BODY, seq=seq)
    frame = build_frame(inner, GEN5_PROFILE)
    waiter = session.state.ack_tracker.expect(opcode, seq)
    session.state.record_command_tx(opcode, seq, frame)
    try:
        await session.client.write_gatt_char(
            GEN5.cmd_to, frame,
            response=_select_write_response(session.client, GEN5.cmd_to),
        )
        return await asyncio.wait_for(waiter, timeout=session.ack_timeout)
    except BaseException:
        session.state.ack_tracker.cancel(waiter)
        raise


async def capture(address: str, seconds: int, out: str) -> int:
    from bleak import BleakClient

    path = Path(out)
    if path.exists():
        raise FileExistsError(f"Refusing to overwrite existing capture: {path}")
    writer = PrivateJsonlWriter(path)
    state = BridgeState(writer=writer)
    client = None
    session = None
    armed_or_attempted = False
    exit_code = 1
    try:
        target = await _find_whoop_target(15.0, address=address, name_filter=None)
        client = BleakClient(target, timeout=45)
        await client.connect()
        session = WhoopWindowsBridgeSession(client, state, ack_timeout=5.0, verbose=True)
        hello = await session.initialize()
        if hello is None or not hello.is_success:
            print("CLIENT_HELLO not acknowledged; refusing AFE experiment")
            return 2
        fw = session.dis_info.get("firmware_revision", "unknown")
        hw = session.dis_info.get("hardware_revision", "unknown")
        print(f"Firmware={fw} hardware={hw}; 0x3F remains UNVERIFIED on this device")
        state.marker("experimental_afe_probe_start", seconds=seconds, opcode=AFE_OPCODE)
        armed_or_attempted = True
        ack = await experimental_afe_ack(session)
        if ack is None or not ack.is_success:
            print(f"AFE opcode not accepted: {ack.result_name if ack else 'timeout'}")
            return 3
        print("0x3F ACK SUCCESS. This does NOT prove optical data is streaming.")
        await asyncio.sleep(seconds)
        exit_code = 0
        return exit_code
    except asyncio.TimeoutError:
        print("AFE command ACK timeout: optical activation NOT confirmed")
        return 4
    except Exception as exc:
        print(f"Probe failed: {type(exc).__name__}: {exc}")
        return 5
    finally:
        if session is not None:
            if armed_or_attempted and client is not None and client.is_connected:
                try:
                    ack = await session.send_command_and_await_ack(
                        CMD_STOP_RAW_DATA, body=b"\x01", await_ack=True
                    )
                    print(f"STOP_RAW_DATA ACK: {ack.result_name if ack else 'timeout'}")
                except Exception as exc:
                    print(f"STOP_RAW_DATA failed: {type(exc).__name__}: {exc}")
            with contextlib.suppress(Exception):
                await session.cleanup()
        if client is not None:
            with contextlib.suppress(Exception):
                await client.disconnect()
        writer.close()
        print(f"Capture saved: {path}")


def main() -> int:
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("--address", required=True)
    p.add_argument("--seconds", type=int, default=30)
    p.add_argument("--out", default="whoop5_afe_3f_research.jsonl")
    p.add_argument("--i-understand-0x3f-is-unverified", action="store_true")
    args = p.parse_args()
    if not 1 <= args.seconds <= 30:
        p.error("--seconds must be 1..30")
    if not args.i_understand_0x3f_is_unverified:
        p.error("Research opcode 0x3F requires --i-understand-0x3f-is-unverified")
    return asyncio.run(capture(args.address, args.seconds, args.out))


if __name__ == "__main__":
    raise SystemExit(main())
