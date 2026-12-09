#!/usr/bin/env python3
"""Executable multi-revision sensor verification lab.

Runs the independent verification harness over retained captures and the
retained SQLite archive, then writes a privacy-safe JSON + Markdown report.
No raw biometric values, serials or MAC addresses are printed or stored.

Usage
-----
    python tools/verify_revisions.py --capture capture.jsonl \
        --capture another.jsonl --archive history.sqlite \
        --out reports/revision-verification.json \
        --markdown reports/revision-verification.md

    # Registry-only sanity (no local captures required):
    python tools/verify_revisions.py --registry-only

Exit status is 0 when every *implemented, observed* revision reaches at least
the decoded stage and the archive is internally consistent; otherwise 1 with a
machine-readable list of blockers.
"""

from __future__ import annotations

import argparse
import json
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT))

from whoop.revision_registry import REGISTRY, registry_rows  # noqa: E402
from whoop.revision_verification import (  # noqa: E402
    CaptureReplay,
    audit_archive,
    audit_revision_coverage,
    render_markdown,
    verify_frames,
)


def _merge_chains(dest, src):
    for revision, chain in src.items():
        existing = dest.get(revision)
        if existing is None:
            dest[revision] = chain
            continue
        existing.frames_received += chain.frames_received
        existing.frames_crc_valid += chain.frames_crc_valid
        existing.frames_identified += chain.frames_identified
        existing.frames_decoded += chain.frames_decoded
        existing.frames_persisted += chain.frames_persisted
        existing.frames_hydrated += chain.frames_hydrated
        existing.frames_consumed += chain.frames_consumed
        existing.decode_failures += chain.decode_failures
        existing.duplicate_frames += chain.duplicate_frames
        existing.timestamp_discontinuities += chain.timestamp_discontinuities
        existing.missing_fields.update(chain.missing_fields)
        for unix in chain.ordered_unix:
            existing.note_duplicate_timestamp(unix)


def build_report(captures: list[str], archive: str | None) -> dict:
    chains = {}
    replay_summaries = []
    for capture in captures:
        replay = CaptureReplay()
        replay.ingest_file(capture)
        per_file = verify_frames(replay.frames)
        _merge_chains(chains, per_file)
        replay_summaries.append(
            {
                "capture_path": str(capture),
                "firmware": replay.firmware,
                "frames": len(replay.frames),
                "reassembler_bad_frames": replay.bad_frames(),
                "reassembler_dropped_bytes": replay.dropped_bytes(),
                "corrupt_lines": replay.corrupt_lines,
                "bad_hex_lines": replay.bad_hex_lines,
            }
        )

    persisted = audit_archive(archive) if archive else None
    revisions = audit_revision_coverage(chains)

    # Production consumer hand-off is only proven for a persisted archive that
    # holds hydrated v18 rows for an observed v18 chain.
    if persisted is not None and 18 in chains and persisted.hydrated_v18 > 0:
        chains[18].mark("consumer")
        chains[18].mark("persisted")
        chains[18].mark("hydrated")
        revisions = audit_revision_coverage(chains)

    blockers: list[str] = []
    for row in revisions:
        if not row["observed_in_capture"]:
            continue
        if row["implemented"] and row["frames_decoded"] == 0:
            blockers.append(f"revision_{row['revision']}_observed_but_undecoded")
        if row["scored"] and row["stage_reached"] not in ("persisted", "hydrated", "consumer"):
            if persisted is not None:
                blockers.append(f"revision_{row['revision']}_scored_but_not_hydrated")
    if persisted is not None:
        if persisted.duplicate_unix:
            blockers.append(f"archive_duplicate_unix={persisted.duplicate_unix}")
        if persisted.timestamp_discontinuities:
            blockers.append(f"archive_timestamp_discontinuities={persisted.timestamp_discontinuities}")
        if persisted.source_contamination:
            blockers.append(f"archive_source_contamination={persisted.source_contamination}")

    return {
        "schema": 1,
        "captures": replay_summaries,
        "archive": str(archive) if archive else None,
        "revisions": revisions,
        "chains": {str(k): v.to_dict() for k, v in sorted(chains.items())},
        "persisted": persisted.to_dict() if persisted else None,
        "blockers": blockers,
        "ok": not blockers,
        "registry": registry_rows(),
    }


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--capture", action="append", default=[], help="Retained capture .jsonl (repeatable)")
    parser.add_argument("--archive", default=None, help="Retained history.sqlite archive")
    parser.add_argument("--out", default="revision-verification.json", help="JSON report path")
    parser.add_argument("--markdown", default=None, help="Markdown report path")
    parser.add_argument("--registry-only", action="store_true", help="Print only the revision registry")
    args = parser.parse_args(argv)

    if args.registry_only:
        print(json.dumps({"schema": 1, "registry": registry_rows()}, indent=2, sort_keys=True))
        return 0

    if not args.capture and not args.archive:
        parser.error("provide at least one --capture or an --archive (or use --registry-only)")

    report = build_report(args.capture, args.archive)
    out_path = Path(args.out)
    out_path.parent.mkdir(parents=True, exist_ok=True)
    out_path.write_text(json.dumps(report, indent=2, sort_keys=True), encoding="utf-8")
    if args.markdown:
        md_path = Path(args.markdown)
        md_path.parent.mkdir(parents=True, exist_ok=True)
        md_path.write_text(_markdown(report, args.capture or ["(none)"]), encoding="utf-8")

    observed = [r for r in report["revisions"] if r["observed_in_capture"]]
    print(
        f"revisions={len(REGISTRY)} observed={len(observed)} "
        f"blockers={len(report['blockers'])} ok={report['ok']}"
    )
    if report["blockers"]:
        print(json.dumps(report["blockers"], indent=2))
    return 0 if report["ok"] else 1


def _markdown(report: dict, captures: list[str]) -> str:
    view = {
        "capture_path": ", ".join(Path(c).name for c in captures),
        "firmware": next((c.get("firmware") for c in report["captures"] if c.get("firmware")), None),
        "reassembler_bad_frames": sum(c["reassembler_bad_frames"] for c in report["captures"]),
        "reassembler_dropped_bytes": sum(c["reassembler_dropped_bytes"] for c in report["captures"]),
        "revisions": report["revisions"],
        "persisted": report["persisted"],
        "source_contamination": (
            [f"live_rr_non_live_sources={report['persisted']['source_contamination']}"]
            if report["persisted"] and report["persisted"]["source_contamination"]
            else []
        ),
    }
    return render_markdown(view)


if __name__ == "__main__":
    raise SystemExit(main())
