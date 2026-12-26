"""Passive, aggregate R20 shape and observational-signature replay.

Reuses the bounded CRC capture reader. Distinguishes live/history routes;
never exports payloads, sensor values, timing, identity or physical independence.
"""
from __future__ import annotations

import argparse
from collections import Counter
import json
from pathlib import Path
from typing import BinaryIO

from tools.v18_relationship_audit import read_member
from whoop.records import decode_live_v20, decode_v20
from whoop.v20_shadow_quality import assess_v20_shadow

_DATA_ROUTE = "fd4b0005-cce1-4033-93ce-002d5875f58a"
_COUNTERS = ("wire_crc_verified", "explicit_frame_rows_ignored", "bad_wire_frames",
             "dropped_wire_bytes", "partial_wire_bytes", "corrupt_lines",
             "bad_chunk", "missing_or_invalid_route", "route_limit_rejections")


def summarize_r20_shadow(stream: BinaryIO, suffix: str) -> dict:
    if suffix not in {".jsonl", ".strapcap"}:
        raise ValueError("Expected a .jsonl or .strapcap capture")
    totals = {"live": Counter(), "history": Counter()}

    def observe(route: str, inner: bytes) -> None:
        if route != _DATA_ROUTE or len(inner) < 2 or inner[1] != 20:
            return
        if inner[0] == 0x2B:
            source, record = "live", decode_live_v20(inner)
        elif inner[0] == 0x2F:
            source, record = "history", decode_v20(inner)
        else:
            return
        counts = totals[source]
        counts["received_frames"] += 1
        if record is None:
            counts["decoder_rejected_frames"] += 1
            return
        counts["decoded_frames"] += 1
        shadow = assess_v20_shadow(record)
        counts[shadow.tail_provenance.value] += 1
        counts["structurally_clean_25hz_frames"] += int(shadow.structurally_clean_25hz)
        counts["observed_tail_compatible_clean_25hz_frames"] += int(shadow.observed_tail_compatible_clean_25hz)
        counts["clean_driven_blocks"] += shadow.clean_driven_blocks
        counts["clean_driven_slots"] += shadow.clean_driven_slots
        counts["sum_per_frame_unique_clean_observational_signatures"] += shadow.unique_clean_observational_signatures

    audit = read_member(stream, suffix, wire_observer=observe)
    return {
        "r20_occurrences_by_route": {name: dict(sorted(c.items())) for name, c in totals.items()},
        "capture_counters": {name: audit.counts[name] for name in _COUNTERS},
        "independent_optical_paths_validated": False,
        "production_metric_validated": False,
    }


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("capture", type=Path)
    args = parser.parse_args()
    with args.capture.open("rb") as stream:
        report = summarize_r20_shadow(stream, args.capture.suffix.lower())
    print(json.dumps(report, indent=2, sort_keys=True))


if __name__ == "__main__":
    main()
