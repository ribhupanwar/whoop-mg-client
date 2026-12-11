#!/usr/bin/env python3
"""Replay the entire retained capture corpus through the verification harness.

Phase 1 driver. It does not reimplement framing or decoding: it feeds every
retained ``.jsonl`` capture (root-level and diagnostic-archive captures) into
``whoop.revision_verification.CaptureReplay`` and reports the per-revision
stage chain. Mirror records are suppressed by the harness, so a bridge
``frame`` row that duplicates a ``chunk`` notification is not counted twice.

Outputs aggregate counts only: no waveforms, no physiological values, no device
identifiers. Captures and reports stay local and are never committed.

Usage:
    python tools/full_corpus_replay.py \
        --capture-root . \
        --capture-root "C:/Users/<user>/strap-private-captures/diag-dec10/captures/aptures" \
        --out "$env:TEMP/strap-corpus-replay.json"
"""

from __future__ import annotations

import argparse
import json
import sys
import time
from collections import Counter
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT))

from whoop.revision_verification import (  # noqa: E402
    CaptureReplay,
    decode_frames,
)


def discover(roots: list[str], *, recursive: bool, limit: int | None) -> list[Path]:
    files: list[Path] = []
    for root in roots:
        path = Path(root)
        if not path.exists():
            print(f"warning: capture root missing: {root}", file=sys.stderr)
            continue
        if path.is_file():
            files.append(path)
            continue
        for suffix in ("*.jsonl", "*.strapcap"):
            pattern = "**/" + suffix if recursive else suffix
            for candidate in path.glob(pattern):
                if candidate.is_file() and candidate.stat().st_size > 0:
                    files.append(candidate)
    files.sort()
    if limit is not None:
        files = files[:limit]
    return files


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--capture-root", action="append", default=[])
    parser.add_argument("--recursive", action="store_true", default=True)
    parser.add_argument("--limit", type=int, default=None,
                        help="only read the first N capture files (smoke test)")
    parser.add_argument("--out", default=None)
    parser.add_argument("--progress-every", type=int, default=100)
    args = parser.parse_args(argv)

    roots = args.capture_root or [str(ROOT)]
    files = discover(roots, recursive=args.recursive, limit=args.limit)
    if not files:
        print("no capture files found", file=sys.stderr)
        return 2
    print(f"replaying {len(files)} capture files from {len(roots)} roots", flush=True)

    merged = {}
    totals = Counter()
    per_file_errors: list[dict] = []
    started = time.time()
    for index, path in enumerate(files, start=1):
        replay = CaptureReplay()
        try:
            replay.ingest_file(path)
        except OSError as error:
            per_file_errors.append({"file": path.name, "error": str(error)})
            continue
        chains, _ = decode_frames(replay.frames)
        for revision, chain in chains.items():
            if revision in merged:
                merged[revision].merge(chain)
            else:
                merged[revision] = chain
        totals["frames"] += len(replay.frames)
        totals["mirrored"] += replay.mirrored_frames
        totals["crc_rejected"] += replay.crc_rejected_frames
        totals["bad_frames"] += replay.bad_frames()
        totals["dropped_bytes"] += replay.dropped_bytes()
        totals["corrupt_lines"] += replay.corrupt_lines
        totals["bad_hex_lines"] += replay.bad_hex_lines
        if args.progress_every and index % args.progress_every == 0:
            elapsed = time.time() - started
            print(f"  {index}/{len(files)} files, {totals['frames']} frames, "
                  f"{elapsed:.0f}s", flush=True)

    rows = []
    for revision in sorted(merged):
        chain = merged[revision]
        row = chain.to_dict()
        row["distinct_payloads"] = len(chain._digests)  # noqa: SLF001 - audit view
        rows.append(row)

    report = {
        "schema": 1,
        "captureRoots": roots,
        "captureFiles": len(files),
        "elapsedSeconds": round(time.time() - started, 1),
        "totals": dict(totals),
        "revisions": rows,
        "errors": per_file_errors,
    }
    if args.out:
        out = Path(args.out)
        out.parent.mkdir(parents=True, exist_ok=True)
        out.write_text(json.dumps(report, indent=2, sort_keys=True), encoding="utf-8")

    print()
    header = (f"{'rev':>4} {'label':<34} {'recv':>8} {'crcv':>8} {'ident':>8} "
              f"{'decd':>8} {'distinct':>9} {'dup':>6} {'conf':>5} {'fail':>5}")
    print(header)
    for row in rows:
        print(f"{row['revision']:>4} {row['label'][:34]:<34} {row['frames_received']:>8} "
              f"{row['frames_crc_verified']:>8} {row['frames_identified']:>8} "
              f"{row['frames_decoded']:>8} {row['distinct_payloads']:>9} "
              f"{row['duplicate_frames']:>6} {row['conflicting_frames']:>5} "
              f"{row['decode_failures']:>5}")
    print()
    print(f"frames={totals['frames']} mirrored={totals['mirrored']} "
          f"crc_rejected={totals['crc_rejected']} reassembler_bad={totals['bad_frames']} "
          f"dropped_bytes={totals['dropped_bytes']}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
