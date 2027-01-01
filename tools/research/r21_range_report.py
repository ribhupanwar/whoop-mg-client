"""Print an aggregate-only R21 range/availability report for an authorized JSONL."""
import argparse
from collections import Counter
import json
from pathlib import Path

from tools.benchmark_activity_mg_capture import reassemble
from whoop.accuracy.r21_range_evidence import inspect_r21_range_evidence


def report(frames):
    records = Counter()
    profiles = Counter()
    issues = Counter()
    for characteristic, inner in frames:
        if characteristic != "fd4b0005_data" or inner[:2] not in (b"\x2b\x15", b"\x2f\x15"):
            continue
        route = "live" if inner[0] == 0x2B else "history"
        records[(route, "seen")] += 1
        evidence = inspect_r21_range_evidence(inner)
        if evidence is None:
            records[(route, "structurally_rejected")] += 1
            continue
        for name, channel in (("accel", evidence.accel), ("gyro", evidence.gyro)):
            profiles[(route, name, channel.range_code, channel.rate_code, channel.flags)] += 1
            for issue in channel.issues:
                issues[(route, name, issue)] += 1
            if channel.reference_values is not None:
                records[(route, f"{name}_reference_available")] += 1
                if not channel.nominal_range_code:
                    records[(route, f"{name}_alternate_reference_available")] += 1
    return {
        "format": "STRAP_R21_RANGE_EVIDENCE_V1",
        "scope": "occurrences only; reference values not physical calibration; no labels or device identity",
        "records": {"/".join(k): v for k, v in sorted(records.items())},
        "issues": {"/".join(k): v for k, v in sorted(issues.items())},
        "profiles": [
            {"route": route, "channel": name, "range_raw": r, "rate_raw": hz, "flags_raw": flags, "records": n}
            for (route, name, r, hz, flags), n in sorted(profiles.items())
        ],
    }


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("capture", type=Path)
    a = p.parse_args()
    if not a.capture.is_file() or a.capture.stat().st_size > 32 * 1024 * 1024:
        p.error("an existing capture of at most 32 MiB is required")
    with a.capture.open(encoding="utf-8") as f:
        frames = reassemble(json.loads(line) for line in f if line.strip())
    if not frames:
        p.error("no original CRC-verified benchmark-format capture frames")
    print(json.dumps(report(frames), indent=2))


if __name__ == "__main__":
    main()
