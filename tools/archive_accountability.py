#!/usr/bin/env python3
"""Audit a retained STRAP history.sqlite archive.

Phase 4 driver. Reports what the archive actually persisted, per revision, and
how much retained evidence has verified capture attribution. It reads strictly
read-only and prints only aggregate counts and schema facts: no payload bytes,
no physiological values and no device identifiers.

Usage:
    python tools/archive_accountability.py --archive path/to/history.sqlite \
        --out "$env:TEMP/archive-accountability.json"
"""

from __future__ import annotations

import argparse
import json
import sqlite3
from collections import Counter
from contextlib import closing
from pathlib import Path

def connect(path: str) -> sqlite3.Connection:
    uri = Path(path).resolve().as_uri() + "?mode=ro"
    return sqlite3.connect(uri, uri=True)


def table_names(connection: sqlite3.Connection) -> list[str]:
    rows = connection.execute(
        "SELECT name FROM sqlite_master WHERE type='table' ORDER BY name"
    ).fetchall()
    return [row[0] for row in rows]


def safe_count(connection: sqlite3.Connection, table: str) -> int | None:
    table = table.replace('"', '""')
    try:
        return connection.execute(f'SELECT COUNT(*) FROM "{table}"').fetchone()[0]
    except sqlite3.DatabaseError:
        return None


def payload_layout(payload: bytes) -> str:
    """Classify a stored payload blob without interpreting physiology."""
    if len(payload) < 2:
        return "too_short"
    return f"type_0x{payload[0]:02X}_rev_{payload[1]}"


def json_layout(payload: bytes, *, history: bool = False) -> str:
    """Name only the stored serialization shape."""
    try:
        row = json.loads(payload)
    except (TypeError, ValueError):
        return "unparseable"
    if not isinstance(row, dict):
        return "json_non_object"
    if history:
        if isinstance(row.get("header"), dict) and row["header"].get("version") == 18:
            return "json_v18_header"
        if "heartRate" in row and "unix" in row:
            return "json_flat_history"
    return "json_object"


def revision_counts(connection: sqlite3.Connection) -> dict:
    rows = dict(connection.execute("SELECT revision, COUNT(*) FROM revision_evidence GROUP BY revision"))
    # Equal bytes from different bands are independent evidence. SQLite can
    # group on disk, so there is no Python allocation per distinct frame.
    distinct = dict(connection.execute("""
        SELECT revision, COUNT(*) FROM (
            SELECT revision, source, payload FROM revision_evidence GROUP BY revision, source, payload
        ) GROUP BY revision
        """))
    lengths: dict[int, dict[str, int]] = {}
    for revision, length, count in connection.execute("""
        SELECT revision, LENGTH(payload), COUNT(*) FROM revision_evidence
        GROUP BY revision, LENGTH(payload) ORDER BY revision, COUNT(*) DESC, LENGTH(payload)
        """):
        by_length = lengths.setdefault(revision, {})
        if len(by_length) < 8:
            by_length[str(length)] = count
    return {
        "rowsByRevision": {str(revision): count for revision, count in rows.items()},
        "distinctByRevision": {str(revision): count for revision, count in distinct.items()},
        "lengthsByRevision": {str(revision): counts for revision, counts in lengths.items()},
        "sourceCount": connection.execute("SELECT COUNT(DISTINCT source) FROM revision_evidence").fetchone()[0],
        "duplicateRows": {str(revision): count - distinct[revision] for revision, count in rows.items()
                          if count != distinct[revision]},
    }


def capture_attribution(connection: sqlite3.Connection) -> dict:
    aggregate: dict[str, int] = {}
    for confidence, verified_source, files in connection.execute("""
        SELECT source_confidence, COALESCE(LENGTH(TRIM(source)) > 0, 0), COUNT(*)
        FROM capture_inventory GROUP BY source_confidence, COALESCE(LENGTH(TRIM(source)) > 0, 0)
        """):
        if verified_source and confidence in ("verified_registry", "explicit_runtime"):
            category = "verified"
        elif verified_source and confidence == "owner_confirmed_same_band":
            category = "owner_confirmed"
        else:
            category = "unattributed"
        aggregate[category] = aggregate.get(category, 0) + files
    return {
        "verifiedFiles": aggregate.get("verified", 0),
        "ownerConfirmedFiles": aggregate.get("owner_confirmed", 0),
        "unattributedFiles": aggregate.get("unattributed", 0),
        "knownUnattributedRecords": connection.execute(
            "SELECT COALESCE(SUM(unattributed_records), 0) FROM capture_inventory"
        ).fetchone()[0],
    }


def audit(path: str) -> dict:
    with closing(connect(path)) as connection:
        connection.execute("PRAGMA temp_store = FILE")
        connection.execute("BEGIN")
        tables = table_names(connection)
        report: dict = {"tables": tables, "rowCounts": {name: safe_count(connection, name) for name in tables}}

        if "revision_evidence" in tables:
            report["revisionEvidence"] = revision_counts(connection)
        if "capture_inventory" in tables:
            report["captureAttribution"] = capture_attribution(connection)

        if "history_sample" in tables:
            layouts = Counter(json_layout(row[0], history=True)
                              for row in connection.execute("SELECT payload FROM history_sample"))
            report["historySampleLayouts"] = dict(layouts.most_common(12))
        if "supplemental_route" in tables:
            layouts = Counter(payload_layout(row[0])
                              for row in connection.execute("SELECT payload FROM supplemental_route"))
            report["supplementalRoutes"] = dict(layouts.most_common(12))
        if "live_rr_record" in tables:
            layouts = Counter(json_layout(row[0]) for row in connection.execute("SELECT payload FROM live_rr_record"))
            report["liveRRRoutes"] = dict(layouts.most_common(12))

        if "history_sync_checkpoint" in tables:
            columns = {row[1] for row in connection.execute("PRAGMA table_info(history_sync_checkpoint)")}
            count_fields = ("received_records", "durable_records", "acknowledged_records", "missing_packets",
                            "recovered_records", "sequence_gaps", "corrupt_frames", "unknown_records")
            fields = [name for name in count_fields if name in columns]
            if fields:
                row = connection.execute(
                    "SELECT " + ", ".join(fields) + " FROM history_sync_checkpoint WHERE id = 1"
                ).fetchone()
                if row is not None:
                    report["syncCheckpoint"] = {name: value for name, value in zip(fields, row) if type(value) is int}
        return report


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--archive", required=True)
    parser.add_argument("--out", default=None)
    args = parser.parse_args(argv)

    report = audit(args.archive)
    text = json.dumps(report, indent=2, sort_keys=True)
    if args.out:
        out = Path(args.out)
        out.parent.mkdir(parents=True, exist_ok=True)
        out.write_text(text, encoding="utf-8")
    print(text)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
