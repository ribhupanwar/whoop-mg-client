#!/usr/bin/env python3
"""Read-only two-backup comparison and compact/new capture audit.

Extract only the two database snapshots and selected capture members to a
private temporary directory. Never extract arbitrary archive paths, modify
source archives, transmit BLE commands or assume a device identity.
Outputs aggregate counts; no device identifiers, payloads or sample times.
"""
from __future__ import annotations

import argparse
from collections import Counter, defaultdict
from contextlib import closing
import json
from pathlib import Path, PurePosixPath
import shutil
import sqlite3
import sys
import tempfile
import zipfile

ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT))

from tools.full_corpus_replay import WireCensus
from tools.replay_production_archive import RECORDED_SOURCE_CONFIDENCE, validate_revision_frame
from whoop import compact_capture
from whoop.revision_verification import CaptureReplay

MAX_DB_BYTES = 8 * 1024**3
MAX_CAPTURE_BYTES = 128 * 1024**2
MIN_FREE_BYTES = 2 * 1024**3


def inventory(archive):
    entries = {}
    for member in archive.infolist():
        if member.is_dir():
            continue
        if member.filename in entries:
            raise ValueError("duplicate ZIP member names")
        entries[member.filename] = member
    return entries


def copy_member(archive, member, destination, limit):
    if not 0 < member.file_size <= limit:
        raise ValueError("member size outside audit budget")
    # Opening and reading the entire member verifies the ZIP container CRC.
    # The member's name is never used as an extraction destination.
    with archive.open(member) as source, destination.open("xb") as out:
        remaining = member.file_size
        while remaining:
            block = source.read(min(1024**2, remaining))
            if not block:
                raise ValueError("truncated ZIP member")
            out.write(block)
            remaining -= len(block)
        if source.read(1):
            raise ValueError("member exceeds declared size")


def db_snapshot(archive, entries, destination):
    if any(name.startswith("history.sqlite-") for name in entries):
        raise ValueError("backup has SQLite sidecars; standalone snapshot not established")
    member = entries.get("history.sqlite")
    if member is None:
        raise ValueError("history.sqlite missing")
    copy_member(archive, member, destination, MAX_DB_BYTES)


def ro_uri(path):
    return path.resolve().as_uri() + "?mode=ro"


def has_table(conn, schema, table):
    return conn.execute(
        f"SELECT 1 FROM {schema}.sqlite_master WHERE type='table' AND name=?", (table,)
    ).fetchone() is not None


def count(conn, sql, params=()):
    return int(conn.execute(sql, params).fetchone()[0])


def history_delta(conn, table, key):
    # Only constant table/key pairs from our native schema are passed here.
    if not all(has_table(conn, schema, table) for schema in ("main", "older")):
        return {"status": "table_missing_in_one_snapshot"}
    before, after = (count(conn, f"SELECT COUNT(*) FROM {schema}.{table}")
                     for schema in ("older", "main"))
    additions = count(conn, f"""
        SELECT COUNT(*) FROM main.{table} n WHERE NOT EXISTS
        (SELECT 1 FROM older.{table} o WHERE o.{key}=n.{key})
    """)
    removals = count(conn, f"""
        SELECT COUNT(*) FROM older.{table} o WHERE NOT EXISTS
        (SELECT 1 FROM main.{table} n WHERE n.{key}=o.{key})
    """)
    changed = count(conn, f"""
        SELECT COUNT(*) FROM main.{table} n JOIN older.{table} o ON n.{key}=o.{key}
        WHERE n.payload IS NOT o.payload OR n.unix IS NOT o.unix
    """)
    if after - before != additions - removals:
        raise ValueError("snapshot key accounting mismatch")
    lo, hi = conn.execute(f"SELECT MIN(unix), MAX(unix) FROM older.{table}").fetchone()
    within = None if lo is None else count(conn, f"""
        SELECT COUNT(*) FROM main.{table} n
        WHERE n.unix BETWEEN ? AND ? AND NOT EXISTS
        (SELECT 1 FROM older.{table} o WHERE o.{key}=n.{key})
    """, (lo, hi))
    return {"status": "compared", "old_rows": before, "new_rows": after,
            "net_rows": after - before, "new_keys": additions,
            "old_keys_absent": removals, "shared_keys_changed": changed,
            "new_keys_inside_old_time_span": within}


def revision_counts(conn):
    result = {}
    for schema, label in (("older", "old"), ("main", "new")):
        result[label] = (dict(conn.execute(
            f"SELECT revision, COUNT(*) FROM {schema}.revision_evidence GROUP BY revision"
        )) if has_table(conn, schema, "revision_evidence") else None)
    return result


def capture_members(entries):
    return {name: item for name, item in entries.items()
            if name.startswith("captures/") and PurePosixPath(name).suffix.lower()
            in (".jsonl", ".strapcap")}


def capture_scope(old, new):
    # ZIP CRC is used only to select changed members, never as protocol CRC.
    return [item for name, item in sorted(new.items())
            if item.file_size > 0 and
            (PurePosixPath(name).suffix.lower() == ".strapcap" or name not in old
             or (item.file_size, item.CRC) != (old[name].file_size, old[name].CRC))]


def audit_captures(archive, older_captures, newer_captures, conn, scratch):
    selected = capture_scope(older_captures, newer_captures)
    names = Counter(PurePosixPath(name).name for name in newer_captures)
    recorded = {}
    if has_table(conn, "main", "capture_inventory"):
        for name, source, confidence in conn.execute(
            "SELECT filename, source, source_confidence FROM capture_inventory"
        ):
            if isinstance(source, str) and source.strip() and confidence in RECORDED_SOURCE_CONFIDENCE:
                recorded[name] = source
    has_revisions = has_table(conn, "main", "revision_evidence")
    has_history = has_table(conn, "main", "history_sample")
    census = WireCensus()
    formats, source_files, errors, rejected = Counter(), Counter(), Counter(), Counter()
    per_revision = defaultdict(Counter)
    v18_present, v18_absent = set(), set()
    completed = 0
    for index, member in enumerate(selected):
        suffix = PurePosixPath(member.filename).suffix.lower()
        name = PurePosixPath(member.filename).name
        destination = scratch / f"capture-{index}{suffix}"
        try:
            copy_member(archive, member, destination, MAX_CAPTURE_BYTES)
            if suffix == ".strapcap":
                # Reject damaged containers in this strict delta report.
                for _ in compact_capture.records(destination, strict=True):
                    pass
            replay = CaptureReplay()
            replay.ingest_file(destination)
            completed += 1
            formats[suffix] += 1
            if replay.bad_frames() or replay.dropped_bytes() or replay.corrupt_lines or replay.bad_hex_lines:
                errors["files_with_decode_or_reassembly_errors"] += 1
            source = recorded.get(name) if names[name] == 1 else None
            source_files["recorded_source" if source else
                         "ambiguous_basename" if names[name] != 1 else "unattributed"] += 1
            for item in replay.frames:
                census.observe(item)
                inner = item.inner
                if len(inner) < 13 or inner[0] not in (0x2B, 0x2F):
                    continue
                rev = inner[1]
                row = per_revision[rev]
                row["observations"] += 1
                if item.synthetic or not item.crc_validated or not item.crc_verified:
                    row["not_independently_verified"] += 1
                    continue
                row["wire_crc_verified"] += 1
                valid, reason = validate_revision_frame(inner)
                if not valid:
                    rejected[f"R{rev}:{reason}"] += 1
                    continue
                row["eligible_reference_layout"] += 1
                epoch = int.from_bytes(inner[7:11], "little")
                subsec = int.from_bytes(inner[11:13], "little")
                sequence = int.from_bytes(inner[3:7], "little")
                if rev == 18:
                    if has_history:
                        present = conn.execute(
                            "SELECT 1 FROM history_sample WHERE unix=?", (epoch,)
                        ).fetchone()
                        (v18_present if present else v18_absent).add(epoch)
                    continue
                if source is None:
                    row["unattributed"] += 1
                elif not has_revisions:
                    row["revision_archive_unavailable"] += 1
                elif conn.execute("""
                    SELECT 1 FROM revision_evidence
                    WHERE source=? AND revision=? AND epoch=? AND subsec=? AND sequence=? AND payload=?
                    """, (source, rev, epoch, subsec, sequence, inner)).fetchone():
                    row["exact_payload_present"] += 1
                else:
                    row["exact_payload_absent"] += 1
        except (OSError, ValueError, zipfile.BadZipFile):
            errors["unreadable_or_invalid_capture_files"] += 1
        finally:
            destination.unlink(missing_ok=True)
    return {
        "selection": "all_nonempty_newer_compact_plus_new_or_changed_nonempty_jsonl",
        "selected_files": len(selected), "completed_files": completed,
        "formats_replayed": dict(formats), "source_resolution_files": dict(source_files),
        "coverage_status": "partial" if errors or completed != len(selected) else "selected_scope_replayed",
        "errors": dict(errors), "wire_accounting": census.to_dict(),
        "per_revision_observations_not_unique_records": dict(per_revision),
        "rejected_reference_layouts": dict(rejected),
        "v18_distinct_epochs_present": len(v18_present) if has_history else None,
        "v18_distinct_epochs_absent": len(v18_absent) if has_history else None,
        "v18_comparison": "timestamp_only_not_payload_or_device_proof",
        "recovered_or_inserted_rows": 0,
    }


def compare_backups(older, newer, *, work_parent=None):
    if older.resolve() == newer.resolve():
        raise ValueError("choose two different archives")
    with zipfile.ZipFile(older) as old_zip, zipfile.ZipFile(newer) as new_zip:
        old_entries, new_entries = inventory(old_zip), inventory(new_zip)
        old_caps, new_caps = capture_members(old_entries), capture_members(new_entries)
        needed = sum(entries["history.sqlite"].file_size for entries in (old_entries, new_entries))
        parent = Path(work_parent) if work_parent else Path(tempfile.gettempdir())
        if shutil.disk_usage(parent).free < needed + MIN_FREE_BYTES + MAX_CAPTURE_BYTES:
            raise ValueError("insufficient temporary disk space")
        with tempfile.TemporaryDirectory(prefix="strap-backup-delta-", dir=parent) as temp:
            scratch = Path(temp)
            old_db, new_db = scratch / "old.sqlite", scratch / "new.sqlite"
            db_snapshot(old_zip, old_entries, old_db)
            db_snapshot(new_zip, new_entries, new_db)
            with closing(sqlite3.connect(ro_uri(new_db), uri=True)) as conn:
                conn.execute("ATTACH DATABASE ? AS older", (ro_uri(old_db),))
                conn.execute("PRAGMA query_only=ON")
                conn.execute("PRAGMA temp_store=FILE")
                return {
                    "mode": "read_only_backup_delta",
                    "history_sample": history_delta(conn, "history_sample", "unix"),
                    "live_rr_record": history_delta(conn, "live_rr_record", "source_id"),
                    "revision_archive_rows": revision_counts(conn),
                    "capture_inventory_nonempty": {
                        label: dict(Counter(PurePosixPath(name).suffix.lower()
                                            for name, member in captures.items() if member.file_size))
                        for label, captures in (("old", old_caps), ("new", new_caps))
                    },
                    "capture_delta": audit_captures(new_zip, old_caps, new_caps, conn, scratch),
                    "native_ios_replay_performed": False,
                    "original_archives_modified": False,
                }


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--older", type=Path, required=True)
    parser.add_argument("--newer", type=Path, required=True)
    parser.add_argument("--out", type=Path, required=True)
    parser.add_argument("--work-parent", type=Path)
    args = parser.parse_args(argv)
    if args.out.exists() or args.out.resolve() in (args.older.resolve(), args.newer.resolve()):
        parser.error("output must be a new file, separate from source archives")
    report = compare_backups(args.older, args.newer, work_parent=args.work_parent)
    with args.out.open("x", encoding="utf-8") as out:
        json.dump(report, out, indent=2, sort_keys=True)
    print(json.dumps(report, indent=2, sort_keys=True))
    return 0 if report["capture_delta"]["coverage_status"] == "selected_scope_replayed" else 2


if __name__ == "__main__":
    raise SystemExit(main())
