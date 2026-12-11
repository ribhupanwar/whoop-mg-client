"""Why is revision_evidence empty? Evaluate the production write gate on real frames.

`HistoryDatabase.isPersistableRevisionFrame` is the gate every revision frame must
pass before it can be queued or committed:

    frame.count in 13...4096
    frame[0] == 0x2F                 (historical Type-47 only)
    frame[1] in {9,10,11,12,16,17,18,19,20,21,22,24,25,26}
    subsec  = u16(frame, 11); subsec < 32768

This tool evaluates that exact predicate over every CRC-validated non-V18 frame in
the retained corpus and reports, per revision, how many frames would be accepted and
the exact reason each rejected frame fails. It also reports the subsec distribution,
because a high-rate record that legitimately uses the full 16-bit subsecond range
would be rejected by the `< 32768` half-scale assumption.

Usage:
    python tools/revision_gate_audit.py --capture-root DIR [DIR...] --recursive
"""

from __future__ import annotations

import argparse
import sys
from collections import Counter, defaultdict
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT))

from whoop.revision_verification import CaptureReplay  # noqa: E402

PERSISTABLE_REVISIONS = {9, 10, 11, 12, 16, 17, 18, 19, 20, 21, 22, 24, 25, 26}


def gate(inner: bytes) -> str | None:
    """Return None when accepted, else the exact rejection reason."""
    if not (13 <= len(inner) <= 4096):
        return f"length_{len(inner)}_outside_13_4096"
    if inner[0] != 0x2F:
        return f"packet_type_0x{inner[0]:02X}_not_historical"
    if inner[1] not in PERSISTABLE_REVISIONS:
        return f"revision_{inner[1]}_not_persistable"
    subsec = inner[11] | (inner[12] << 8)
    if subsec >= 32768:
        return "subsec_q15_at_or_above_half_scale"
    return None


def discover(roots, recursive):
    files = []
    for root in roots:
        base = Path(root)
        if base.is_file():
            files.append(base)
        elif base.is_dir():
            files.extend(sorted(base.rglob("*.jsonl") if recursive else base.glob("*.jsonl")))
    return [f for f in files if f.is_file() and f.stat().st_size > 0]


def main(argv=None) -> int:
    parser = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    parser.add_argument("--capture-root", action="append", required=True)
    parser.add_argument("--recursive", action="store_true")
    parser.add_argument("--out", default=None)
    args = parser.parse_args(argv)

    files = discover(args.capture_root, args.recursive)
    accepted = Counter()
    rejected = Counter()
    reasons = defaultdict(Counter)
    subsec_max = defaultdict(int)
    subsec_over = Counter()
    inner_types = defaultdict(Counter)
    non_revision_transports = Counter()

    for path in files:
        replay = CaptureReplay()
        try:
            replay.ingest_file(path)
        except OSError:
            continue
        for frame in replay.frames:
            inner = frame.inner
            # Only 0x2F (historical) and 0x2B (live raw) carry a record revision
            # in inner[1]. Elsewhere that byte is a sequence number or sub-channel,
            # and reading it as a revision invents hundreds of phantom revisions.
            if not inner or inner[0] not in (0x2F, 0x2B) or len(inner) < 13:
                if inner:
                    non_revision_transports[f"0x{inner[0]:02X}"] += 1
                continue
            if inner[1] == 18:
                continue
            revision = inner[1]
            reason = gate(inner)
            inner_types[revision][f"0x{inner[0]:02X}"] += 1
            if reason is None:
                accepted[revision] += 1
                subsec = inner[11] | (inner[12] << 8)
                subsec_max[revision] = max(subsec_max[revision], subsec)
            else:
                rejected[revision] += 1
                reasons[revision][reason] += 1
                if reason == "subsec_q15_at_or_above_half_scale":
                    subsec_over[revision] += 1

    print(f"files={len(files)}")
    print(f"{'rev':>4} {'accepted':>9} {'rejected':>9} {'maxSubsec':>10} {'over':>7}  innerTypes")
    for revision in sorted(set(accepted) | set(rejected)):
        print(f"{revision:>4} {accepted[revision]:>9} {rejected[revision]:>9} "
              f"{subsec_max[revision]:>10} {subsec_over[revision]:>7}  "
              f"{dict(inner_types[revision])}")
    print("\nrejection reasons")
    for revision in sorted(reasons):
        print(f"  rev {revision}: {dict(reasons[revision])}")
    print(f"\nnon-revision-bearing transports (excluded): {dict(non_revision_transports)}")

    if args.out:
        import json
        Path(args.out).write_text(json.dumps({
            "files": len(files),
            "accepted": {str(k): v for k, v in accepted.items()},
            "rejected": {str(k): v for k, v in rejected.items()},
            "reasons": {str(k): dict(v) for k, v in reasons.items()},
            "maxSubsec": {str(k): v for k, v in subsec_max.items()},
            "innerTypes": {str(k): dict(v) for k, v in inner_types.items()},
        }, indent=2), encoding="utf-8")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
