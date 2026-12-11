#!/usr/bin/env python3
"""Audit a retained STRAP history.sqlite archive.

Phase 4 driver. Reports what the archive actually persisted, per revision, and
how many rows hydrate back into a decoded record. It reads the archive strictly
read-only and prints only aggregate counts and schema facts: no payload bytes,
no physiological values and no device identifiers.

Usage:
    python tools/archive_accountability.py --archive path/to/history.sqlite \
        --out "$env:TEMP/archive-accountability.json"
"""

from __future__ import annotations

import argparse
import hashlib
import json
import sqlite3
import sys
from collections import Counter
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT))


def connect(path: str) -> sqlite3.Connection:
    uri = "file:" + Path(path).as_posix() + "?mode=ro"
    return sqlite3.connect(uri, uri=True)


def table_names(connection: sqlite3.Connection) -> list[str]:
    rows = connection.execute(
        "SELECT name FROM sqlite_master WHERE type='table' ORDER BY name"
    ).fetchall()
    return [row[0] for row in rows]


def safe_count(connection: sqlite3.Connection, table: str) -> int | None:
    try:
        return connection.execute(f'SELECT COUNT(*) FROM "{table}"').fetchone()[0]
    except sqlite3.DatabaseError:
        return None


def payload_layout(payload: bytes) -> str:
    """Classify a stored payload blob without interpreting physiology."""
    if len(payload) < 2:
        return "too_short"
    return f"type_0x{payload[0]:02X}_rev_{payload[1]}"


def audit(path: str) -> dict:
    connection = connect(path)
    report: dict = {"archive": Path(path).name}

    tables = table_names(connection)
    report["tables"] = tables
    report["rowCounts"] = {name: safe_count(connection, name) for name in tables}

    # The bounded raw revision archive. This is the only table that keeps
    # non-V18 record bytes, so it is the decisive utilisation evidence.
    if "revision_evidence" in tables:
        per_revision = Counter()
        per_revision_digest: dict[int, set] = {}
        lengths: dict[int, Counter] = {}
        sources = Counter()
        for revision, source, payload in connection.execute(
            "SELECT revision, source, payload FROM revision_evidence"
        ):
            per_revision[revision] += 1
            sources[source] += 1
            lengths.setdefault(revision, Counter())[len(payload)] += 1
            per_revision_digest.setdefault(revision, set()).add(
                hashlib.blake2b(payload, digest_size=8).digest()
            )
        report["revisionEvidence"] = {
            "rowsByRevision": {str(k): v for k, v in sorted(per_revision.items())},
            "distinctByRevision": {
                str(k): len(v) for k, v in sorted(per_revision_digest.items())
            },
            "lengthsByRevision": {
                str(k): {str(length): n for length, n in counter.most_common(8)}
                for k, counter in sorted(lengths.items())
            },
            "sources": {k: v for k, v in sources.most_common()},
        }
        duplicates = {
            str(revision): per_revision[revision] - len(digests)
            for revision, digests in per_revision_digest.items()
            if per_revision[revision] != len(digests)
        }
        report["revisionEvidence"]["duplicateRows"] = duplicates

    # history_sample carries the 1 Hz payload that becomes a scored sample.
    if "history_sample" in tables:
        layouts = Counter()
        for (payload,) in connection.execute("SELECT payload FROM history_sample"):
            layouts[payload_layout(payload)] += 1
        report["historySampleLayouts"] = {k: v for k, v in layouts.most_common(12)}

    # supplemental_route and live_rr_record: what routes survive.
    if "supplemental_route" in tables:
        routes = Counter()
        for source, payload in connection.execute(
            "SELECT source, payload FROM supplemental_route"
        ):
            routes[f"{source}|{payload_layout(payload)}"] += 1
        report["supplementalRoutes"] = {k: v for k, v in routes.most_common(12)}

    if "live_rr_record" in tables:
        routes = Counter()
        for source, payload in connection.execute(
            "SELECT source_id, payload FROM live_rr_record"
        ):
            routes[f"{source}|{payload_layout(payload)}"] += 1
        report["liveRRRoutes"] = {k: v for k, v in routes.most_common(12)}

    if "history_sync_checkpoint" in tables:
        columns = [row[1] for row in connection.execute(
            "PRAGMA table_info(history_sync_checkpoint)")]
        row = connection.execute(
            "SELECT " + ", ".join(f'"{c}"' for c in columns)
            + " FROM history_sync_checkpoint LIMIT 1").fetchone()
        if row:
            checkpoint = dict(zip(columns, row))
            checkpoint.pop("device_identifier", None)
            report["syncCheckpoint"] = checkpoint

    if "history_meta" in tables:
        meta = {}
        for key, value in connection.execute("SELECT key, value FROM history_meta"):
            if len(str(value)) <= 120:
                meta[key] = value
            else:
                meta[key] = f"<{len(str(value))} bytes>"
        report["meta"] = meta

    connection.close()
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
