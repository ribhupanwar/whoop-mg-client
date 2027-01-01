"""Windows WHOOP 5.0 / MG BLE Bridge CLI (firmware 50.43.x / WG50).

Connects over Bleak/WinRT, runs safe CLIENT_HELLO initialization with verified
COMMAND_RESPONSE ACK gating, executes a bounded TOGGLE_REALTIME_HR (3) capture
first, then a bounded START_RAW_DATA (81) + TOGGLE_IMU_MODE (106) capture, with
guaranteed cleanup, per-layer packet counters, and private JSONL export.

Keep Bluetooth OFF on your phone while running (BLE is one-central).
"""

from __future__ import annotations

import argparse
import asyncio
import sys

from whoop.windows_bridge import run_windows_bridge


def _configure_stdio() -> None:
    for stream_name in ("stdout", "stderr"):
        stream = getattr(sys, stream_name, None)
        if hasattr(stream, "reconfigure"):
            stream.reconfigure(encoding="utf-8", errors="replace")


def parse_args(argv: list[str] | None = None) -> argparse.Namespace:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--address", help="Bluetooth MAC address (skips general scan)")
    parser.add_argument("--name", help="Filter advertised device name substring")
    parser.add_argument("--scan-timeout", type=float, default=15.0, help="Scan timeout seconds")
    parser.add_argument(
        "--hr-seconds",
        type=float,
        default=20.0,
        help="Bounded TOGGLE_REALTIME_HR (3) capture duration in seconds (0 to skip)",
    )
    parser.add_argument(
        "--imu-seconds",
        type=float,
        default=15.0,
        help="Bounded START_RAW_DATA (81) + TOGGLE_IMU_MODE (106) capture seconds (0 to skip)",
    )
    parser.add_argument(
        "--ack-timeout",
        type=float,
        default=5.0,
        help="Seconds to wait for COMMAND_RESPONSE ACKs on fd4b0003",
    )
    parser.add_argument(
        "--out",
        default="whoop5_bridge_capture.jsonl",
        help="Private JSONL capture path (gitignored *.jsonl)",
    )
    parser.add_argument(
        "--hello-only",
        action="store_true",
        help="Run DIS read + CLIENT_HELLO (0x91) ACK verification only, then exit",
    )
    parser.add_argument(
        "--r22-readback-only",
        action="store_true",
        help="Opt-in read-only R22/R26 named feature queries; no raw collection or history drain",
    )
    parser.add_argument(
        "--hello-first",
        action="store_true",
        help="Diagnostic only: defer DIS until a positive HELLO ACK (requires --r22-readback-only)",
    )
    parser.add_argument(
        "--probe-modes",
        action="store_true",
        help="Send read-only GET_CLOCK (0x0B) & GET_DATA_RANGE (0x22) control queries",
    )
    parser.add_argument(
        "--history-peek-seconds",
        type=float,
        default=0.0,
        help="Optional non-destructive SEND_HISTORICAL_DATA (22) peek seconds followed by ABORT (20)",
    )
    parser.add_argument("--verbose", action="store_true", help="Log every command/ACK line")
    args = parser.parse_args(argv)
    if args.r22_readback_only and (args.hello_only or args.probe_modes or args.history_peek_seconds != 0):
        parser.error("--r22-readback-only cannot be combined with other probe modes")
    if args.hello_first and not args.r22_readback_only:
        parser.error("--hello-first requires --r22-readback-only")
    return args


def main(argv: list[str] | None = None) -> int:
    _configure_stdio()
    args = parse_args(argv)
    try:
        summary = asyncio.run(
            run_windows_bridge(
                address=args.address,
                name_filter=args.name,
                scan_timeout=args.scan_timeout,
                hr_seconds=args.hr_seconds,
                imu_seconds=args.imu_seconds,
                ack_timeout=args.ack_timeout,
                out_path=args.out,
                hello_only=args.hello_only,
                probe_modes=args.probe_modes,
                r22_readback_only=args.r22_readback_only,
                hello_first=args.hello_first,
                history_peek_seconds=args.history_peek_seconds,
                verbose=args.verbose,
            )
        )
    except KeyboardInterrupt:
        print("\nInterrupted; cleanup completed.")
        return 130
    except Exception as exc:
        print(f"\nBridge error: {type(exc).__name__}: {exc}")
        return 1
    return int(summary.get("exit_code", 0))


if __name__ == "__main__":
    raise SystemExit(main())
