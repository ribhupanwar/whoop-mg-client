"""Read-only, aggregate diagnostic census of CRC-verified Gen5 history frames.

Reuse the existing capture reader (including its bounds, CRC checks and
mirror separation). No tokens, timestamps, IDs or payloads are printed. A
count is an occurrence, not a unique or durable marker. This cannot establish
transfer completion, physical-device origin or a safe firmware ACK policy.
"""
from __future__ import annotations

import argparse
from collections import Counter
import json
from pathlib import Path
from typing import BinaryIO

from tools.v18_relationship_audit import read_member
from whoop.history_marker_shapes import HistoryMarkerShape, inspect_history_marker_shape

_DATA_ROUTE = "fd4b0005-cce1-4033-93ce-002d5875f58a"
_WIRE_COUNTS = (
    "raw_chunks", "wire_crc_verified", "explicit_frame_rows_ignored",
    "bad_wire_frames", "dropped_wire_bytes", "partial_wire_bytes",
    "corrupt_lines", "bad_chunk", "missing_or_invalid_route",
    "route_limit_rejections",
)


def summarize_history_markers(stream: BinaryIO, suffix: str) -> dict:
    if suffix not in {".jsonl", ".strapcap"}:
        raise ValueError("Expected a .jsonl or .strapcap capture")
    shapes: Counter[str] = Counter()

    def observe(route: str, inner: bytes) -> None:
        if route != _DATA_ROUTE:
            return
        shape = inspect_history_marker_shape(inner)
        if shape != HistoryMarkerShape.NOT_METADATA:
            shapes[shape.value] += 1

    # A wire observer sees only raw reassembled, CRC-verified chunks.
    # Explicit frame rows are not independent observations.
    audit = read_member(stream, suffix, wire_observer=observe)
    return {
        "history_marker_occurrences": sum(shapes.values()),
        "history_marker_shapes": dict(sorted(shapes.items())),
        "capture_counters": {key: audit.counts[key] for key in _WIRE_COUNTS},
        "ack_or_completion_validated": False,
    }


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("capture", type=Path)
    args = parser.parse_args()
    with args.capture.open("rb") as stream:
        report = summarize_history_markers(stream, args.capture.suffix.lower())
    print(json.dumps(report, indent=2, sort_keys=True))


if __name__ == "__main__":
    main()
