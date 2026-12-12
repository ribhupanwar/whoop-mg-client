#!/usr/bin/env python3
"""Replay the entire retained capture corpus through the verification harness.

Phase 1 driver. It does not reimplement framing or decoding: it feeds every
retained ``.jsonl`` and ``.strapcap`` capture (root-level and diagnostic-archive captures) into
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

from whoop import compact_capture  # noqa: E402
from whoop.revision_verification import (  # noqa: E402
    CaptureReplay,
    CapturedFrame,
    classify_frame,
    decode_frames,
)


class WireCensus:
    """Account for every retained frame without treating control bytes as revisions.

    Counters describe frame occurrences after mirror suppression, not unique
    physical observations. CRC assertions without raw-wire verification remain
    separate. A revision selector is not proof of a supported layout.
    """

    _PROVENANCE = ("wire_crc_verified", "asserted_only", "crc_rejected", "synthetic")

    def __init__(self) -> None:
        self.packet_types: dict[str, Counter] = {
            f"0x{packet:02X}": Counter() for packet in (0x28, 0x2B, 0x2F, 0x33, 0x34)
        }
        self.revision_selectors: dict[str, Counter] = {}
        self.classifications: Counter = Counter()

    def observe(self, frame: CapturedFrame) -> None:
        if frame.synthetic:
            provenance = "synthetic"
        elif not frame.crc_validated:
            provenance = "crc_rejected"
        elif frame.crc_verified:
            provenance = "wire_crc_verified"
        else:
            provenance = "asserted_only"
        inner = frame.inner
        packet = f"0x{inner[0]:02X}" if inner else "empty"
        self.packet_types.setdefault(packet, Counter())[provenance] += 1
        revision, spec, rejection = classify_frame(inner)
        if rejection is not None:
            classification = rejection
        elif spec is not None and spec.decode is None:
            # A vendor category can be registered without a verified decoder.
            # Keep this distinct from both unregistered selectors and decodable
            # revision transports; registration alone is not decoding success.
            classification = f"revision_{revision}_registered_{spec.support}"
        else:
            classification = "recognized_revision_transport"
        self.classifications[classification] += 1
        if revision is not None:
            key = f"{packet}/R{revision}"
            self.revision_selectors.setdefault(key, Counter())[provenance] += 1

    @classmethod
    def _rows(cls, counts: dict[str, Counter]) -> dict:
        return {
            key: {
                "frames": sum(counter.values()),
                **{status: counter[status] for status in cls._PROVENANCE},
            }
            for key, counter in sorted(counts.items())
        }

    def to_dict(self) -> dict:
        return {
            "frames": sum(self.classifications.values()),
            "packet_types": self._rows(self.packet_types),
            "revision_selectors": self._rows(self.revision_selectors),
            "classifications": dict(sorted(self.classifications.items())),
        }


def discover(roots: list[str], *, recursive: bool, limit: int | None) -> list[Path]:
    files: list[Path] = []
    for root in roots:
        path = Path(root)
        if not path.exists():
            print(f"warning: capture root missing: {root}", file=sys.stderr)
            continue
        if path.is_file():
            if path.stat().st_size > 0:
                files.append(path)
            continue
        for suffix in ("*.jsonl", "*.strapcap"):
            pattern = "**/" + suffix if recursive else suffix
            for candidate in path.glob(pattern):
                if candidate.is_file() and candidate.stat().st_size > 0:
                    files.append(candidate)
    # Overlapping directory roots or a file listed separately are not new
    # observations. Keep one canonical path for each selected capture.
    files = sorted({path.resolve() for path in files})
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
    parser.add_argument("--expected-jsonl-count", type=int, default=None,
                        help="expected selected nonempty JSONL captures from inventory")
    parser.add_argument("--expected-compact-count", type=int, default=None,
                        help="expected selected nonempty STRAPCAP captures from inventory")
    parser.add_argument("--progress-every", type=int, default=100)
    args = parser.parse_args(argv)
    for expected in (args.expected_jsonl_count, args.expected_compact_count):
        if expected is not None and expected < 0:
            parser.error("expected capture counts must be nonnegative")

    roots = args.capture_root or [str(ROOT)]
    files = discover(roots, recursive=args.recursive, limit=args.limit)
    if not files:
        print("no capture files found", file=sys.stderr)
        return 2
    print(f"replaying {len(files)} capture files from {len(roots)} roots", flush=True)
    selected = Counter(path.suffix.lower() for path in files)
    replayed = Counter()
    expectations = {suffix: expected for suffix, expected in (
        (".jsonl", args.expected_jsonl_count),
        (".strapcap", args.expected_compact_count),
    ) if expected is not None}
    mismatches = {suffix: {"expected": expected, "selected": selected[suffix]}
                  for suffix, expected in expectations.items()
                  if selected[suffix] != expected}
    compact_integrity_failures = []
    compact_integrity_checked = 0

    merged = {}
    totals = Counter()
    wire_census = WireCensus()
    per_file_errors: list[dict] = []
    started = time.time()
    for index, path in enumerate(files, start=1):
        replay = CaptureReplay()
        suffix = path.suffix.lower()
        if suffix == compact_capture.SUFFIX:
            # Salvage remains useful, but an interrupted/corrupt local envelope
            # is not evidence of complete capture coverage. Validate separately
            # so the existing tolerant replay can retain intact observations.
            try:
                for _ in compact_capture.records(path, strict=True):
                    pass
                compact_integrity_checked += 1
            except (OSError, ValueError) as error:
                compact_integrity_failures.append({"file": path.name, "error": str(error)})
        try:
            replay.ingest_file(path)
        except (OSError, ValueError) as error:
            per_file_errors.append({"file": path.name, "error": str(error)})
            continue
        replayed[suffix] += 1
        for frame in replay.frames:
            wire_census.observe(frame)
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
        "wire_accounting": wire_census.to_dict(),
        "capture_coverage": {
            "selected_by_format": dict(sorted(selected.items())),
            "replayed_by_format": dict(sorted(replayed.items())),
            "expected_by_format": expectations,
            "expectation_mismatches": mismatches,
            "limit_applied": args.limit is not None,
            "compact_integrity_checked": compact_integrity_checked,
            "compact_integrity_failures": compact_integrity_failures,
            "selected_file_status": "partial" if per_file_errors or compact_integrity_failures else "replayed",
            "inventory_status": ("mismatch" if mismatches else
                                 "matched" if len(expectations) == 2 else "not_fully_checked"),
        },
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
    print("\nPacket-type census (retained frame occurrences)")
    for packet, row in report["wire_accounting"]["packet_types"].items():
        print(f"  {packet}: total={row['frames']} wire_crc_verified={row['wire_crc_verified']} "
              f"asserted_only={row['asserted_only']} rejected={row['crc_rejected']} "
              f"synthetic={row['synthetic']}")
    # Report useful partial counts, but never return success for an explicitly
    # mismatched inventory or a damaged capture container.
    if mismatches or per_file_errors or compact_integrity_failures:
        print("Capture coverage incomplete; see capture_coverage and errors in the report.", file=sys.stderr)
        return 2
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
