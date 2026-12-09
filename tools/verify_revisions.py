#!/usr/bin/env python3
"""Executable multi-revision sensor verification and retained-capture replay.

Examples:
    python tools/verify_revisions.py --capture capture.jsonl \
        --capture ecg-probe.jsonl --archive history.sqlite \
        --out %LOCALAPPDATA%/Temp/strap-revisions.json \
        --markdown %LOCALAPPDATA%/Temp/strap-revisions.md

    python tools/verify_revisions.py --registry-only

Reports contain aggregate counts, integrity findings and availability flags,
not raw waveforms, physiological values, serial numbers or MAC addresses. Real
capture/archive inputs and generated reports remain local; do not commit them.

Exit status is 1 for decode/integrity blockers. ``--strict`` also fails on
findings such as duplicates, timestamp gaps or validated records absent from a
provided archive. Unobserved revisions are reported, never synthesized to pass.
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
    decode_frames,
    reconcile_archive,
    render_markdown,
    wanted_archive_identities,
)


def _merge_chains(dest, src) -> None:
    for revision, chain in src.items():
        if revision not in dest:
            dest[revision] = chain
        else:
            dest[revision].merge(chain)


def build_report(captures: list[str], archive: str | None) -> dict:
    chains = {}
    decoded_frames = []
    replay_summaries = []
    for capture in captures:
        replay = CaptureReplay()
        replay.ingest_file(capture)
        per_file, per_file_decoded = decode_frames(replay.frames)
        _merge_chains(chains, per_file)
        decoded_frames.extend(per_file_decoded)
        replay_summaries.append(
            {
                "capture_path": str(capture),
                "firmware": replay.firmware,
                "frames": len(replay.frames),
                "capture_sources": dict(replay.source_counts),
                "mirrored_frames": replay.mirrored_frames,
                "crc_rejected_frames": replay.crc_rejected_frames,
                "reassembler_bad_frames": replay.bad_frames(),
                "reassembler_dropped_bytes": replay.dropped_bytes(),
                "corrupt_lines": replay.corrupt_lines,
                "bad_hex_lines": replay.bad_hex_lines,
            }
        )

    persisted = None
    if archive:
        wanted_v18, wanted_raw = wanted_archive_identities(decoded_frames)
        persisted = audit_archive(archive, wanted_v18=wanted_v18, wanted_raw=wanted_raw)
        reconcile_archive(chains, decoded_frames, persisted)
    revisions = audit_revision_coverage(chains)

    blockers: list[str] = []
    findings: list[str] = []
    for row in revisions:
        revision = row["revision"]
        if not row["observed_in_capture"]:
            continue
        if row["implemented"] and row["frames_decoded"] == 0:
            blockers.append(f"revision_{revision}_observed_but_undecoded")
        if row["archive_checked"] and row["scored"] and row["frames_decoded"] and not row["frames_hydrated"]:
            blockers.append(f"revision_{revision}_scored_but_not_hydrated")
        for issue in row["issues"]:
            finding = f"revision_{revision}:{issue}"
            if issue.startswith(("identified_frames_failed_decode", "decode_failures=", "persisted_not_hydrated=")):
                blockers.append(finding)
            else:
                findings.append(finding)
    for capture in replay_summaries:
        name = Path(capture["capture_path"]).name
        if capture["reassembler_bad_frames"]:
            blockers.append(f"{name}:reassembler_bad_frames={capture['reassembler_bad_frames']}")
        if capture["corrupt_lines"] or capture["bad_hex_lines"]:
            findings.append(
                f"{name}:corrupt_lines={capture['corrupt_lines']},bad_hex={capture['bad_hex_lines']}"
            )
        if capture["crc_rejected_frames"]:
            findings.append(f"{name}:crc_rejected_frames={capture['crc_rejected_frames']}")
    if persisted is not None:
        if persisted.invalid_payload_rows:
            blockers.append(f"archive_invalid_payload_rows={persisted.invalid_payload_rows}")
        if persisted.invalid_revision_rows:
            blockers.append(f"archive_invalid_revision_rows={persisted.invalid_revision_rows}")
        if persisted.payload_unix_mismatches:
            blockers.append(f"archive_payload_unix_mismatches={persisted.payload_unix_mismatches}")
        if persisted.source_contamination:
            blockers.append(f"archive_source_contamination={persisted.source_contamination}")
        if persisted.revision_identity_conflicts:
            blockers.append(f"archive_revision_identity_conflicts={persisted.revision_identity_conflicts}")
        if persisted.cross_source_revision_conflicts:
            blockers.append(f"archive_cross_source_revision_conflicts={persisted.cross_source_revision_conflicts}")

    # Preserve order while removing duplicate messages emitted by merged files.
    blockers = list(dict.fromkeys(blockers))
    findings = list(dict.fromkeys(findings))
    return {
        "schema": 2,
        "captures": replay_summaries,
        "archive": str(archive) if archive else None,
        "revisions": revisions,
        "chains": {str(key): value.to_dict() for key, value in sorted(chains.items())},
        "persisted": persisted.to_dict() if persisted else None,
        "blockers": blockers,
        "findings": findings,
        "ok": not blockers,
        "registry": registry_rows(),
    }


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--capture", action="append", default=[], help="Retained capture .jsonl (repeatable)")
    parser.add_argument("--archive", default=None, help="Retained production history.sqlite archive")
    parser.add_argument("--out", default="revision-verification.json", help="Local JSON report path")
    parser.add_argument("--markdown", default=None, help="Local Markdown report path")
    parser.add_argument("--registry-only", action="store_true", help="Print only the revision registry")
    parser.add_argument("--strict", action="store_true", help="Fail on actionable findings as well as blockers")
    args = parser.parse_args(argv)

    if args.registry_only:
        print(json.dumps({"schema": 2, "registry": registry_rows()}, indent=2, sort_keys=True))
        return 0
    if not args.capture and not args.archive:
        parser.error("provide at least one --capture or --archive (or use --registry-only)")

    report = build_report(args.capture, args.archive)
    out_path = Path(args.out)
    out_path.parent.mkdir(parents=True, exist_ok=True)
    out_path.write_text(json.dumps(report, indent=2, sort_keys=True), encoding="utf-8")
    if args.markdown:
        md_path = Path(args.markdown)
        md_path.parent.mkdir(parents=True, exist_ok=True)
        md_path.write_text(_markdown(report, args.capture or ["(none)"]), encoding="utf-8")

    observed = [row for row in report["revisions"] if row["observed_in_capture"]]
    print(
        f"revisions={len(REGISTRY)} observed={len(observed)} "
        f"findings={len(report['findings'])} blockers={len(report['blockers'])} ok={report['ok']}"
    )
    if report["findings"]:
        print("findings:")
        print(json.dumps(report["findings"], indent=2))
    if report["blockers"]:
        print("blockers:")
        print(json.dumps(report["blockers"], indent=2))
    return int(bool(report["blockers"] or (args.strict and report["findings"])))


def _markdown(report: dict, captures: list[str]) -> str:
    view = {
        "capture_path": ", ".join(Path(capture).name for capture in captures),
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
        "findings": report["findings"],
        "blockers": report["blockers"],
    }
    return render_markdown(view)


if __name__ == "__main__":
    raise SystemExit(main())
