#!/usr/bin/env python3
"""Bounded offline census of recorded V18 source/hash evidence.

Read an already frozen, standalone private SQLite snapshot. Never write to
STRAP's archive, infer physical ownership, modify the selected row, or emit
record identifiers, source labels, payloads, digests or physiological values.
"""
from __future__ import annotations

import argparse
import base64
from collections import Counter, defaultdict
from contextlib import closing
from dataclasses import dataclass
import hashlib
import heapq
from itertools import groupby
import json
import os
from pathlib import Path
import re
import sqlite3
import stat
import struct
import uuid

MAX_WINDOW_SECONDS = 7 * 86400
MAX_ROWS = 250_000
MAX_SECOND_ROWS = 8192
MAX_RECEIPTS = 128
MAX_RECEIPT_BYTES = 1_048_576
MAX_TOTAL_DIGESTS = 65_536
MAX_SELECTED_BYTES = 128 * 1024
MAX_SQL_TICKS = 100_000  # every 1000 VDBE operations
U32 = 2**32 - 1
HEX64 = re.compile(r"^[0-9a-f]{64}$")

# This is purely a research view over existing structures; no schema migration.
TABLE_COLUMNS = {
    "history_sample": {"unix", "payload"},
    "revision_evidence": {"source", "revision", "epoch", "subsec", "sequence", "payload", "provenance"},
    "revision_evidence_conflict": {
        "source", "revision", "packet_type", "epoch", "subsec", "sequence",
        "first_payload_sha256", "conflicting_payload_sha256", "conflicting_payload",
    },
    "history_sequence_evidence": {"device", "sequence", "unix", "inner"},
    "history_burst_receipt": {"device", "payload", "recovery_pending"},
    "capture_inventory": {"filename", "source", "source_confidence", "last_error"},
}


class AuditError(ValueError):
    """Private-local audit fails with a safe, non-identifying diagnostic."""


def require(condition: bool, reason: str) -> None:
    if not condition:
        raise AuditError(reason)


def strict_int(value, minimum: int, maximum: int) -> bool:
    return type(value) is int and minimum <= value <= maximum


def source_label(value) -> bool:
    return (isinstance(value, str) and 0 < len(value.encode("utf-8")) <= 128
            and value.strip() == value and "\0" not in value)


def safe_capture_name(value) -> bool:
    return (isinstance(value, str) and 0 < len(value.encode("utf-8")) <= 512
            and value not in (".", "..") and "/" not in value and "\\" not in value
            and "\0" not in value)


def strict_json(blob: bytes):
    def unique(pairs):
        result = {}
        for key, value in pairs:
            require(key not in result, "duplicate JSON key")
            result[key] = value
        return result

    def bad_constant(_):
        raise AuditError("non-finite JSON")

    require(isinstance(blob, bytes), "expected SQLite BLOB")
    return json.loads(blob.decode("utf-8"), object_pairs_hook=unique, parse_constant=bad_constant)


def b64(value, size: int | None = None) -> bytes:
    require(isinstance(value, str), "encoded value absent")
    raw = base64.b64decode(value, validate=True)
    require(base64.b64encode(raw).decode("ascii") == value, "noncanonical base64")
    require(size is None or len(raw) == size, "encoded value size")
    return raw


def digest(data: bytes) -> bytes:
    return hashlib.sha256(data).digest()


@dataclass(frozen=True)
class Header:
    unix: int
    sequence: int
    subsec: int
    flags: int


@dataclass(frozen=True)
class Observation:
    # The label is a recorded source only. Nothing here authenticates a peer.
    source: str
    header: Header
    wire_hash: bytes


def wire_header(raw) -> Header | None:
    # Match production structural scope for historical V18 (not live or
    # arbitrary revisions). No physiological decoding or scoring in this tool.
    if not isinstance(raw, bytes) or len(raw) != 112 or raw[:2] != b"\x2f\x12":
        return None
    seq, unix, phase = struct.unpack_from("<IIH", raw, 3)
    if not strict_int(unix, 1, U32):
        return None
    return Header(unix, seq, phase, raw[2])


def observation(source, unix, sequence, subsec, raw) -> Observation | None:
    h = wire_header(raw)
    if (not source_label(source) or h is None or not strict_int(unix, 1, U32)
            or not strict_int(sequence, 0, U32)
            or (subsec is not None and not strict_int(subsec, 0, 65535))
            or h.unix != unix or h.sequence != sequence
            or (subsec is not None and h.subsec != subsec)):
        return None
    return Observation(source, h, digest(raw))


def selected_header(unix, raw) -> Header | None:
    try:
        h = strict_json(raw)["header"]
        require(isinstance(h, dict) and type(h["version"]) is int and h["version"] == 18,
                "selected revision")
        require(strict_int(h["unix"], 1, U32) and h["unix"] == unix
                and strict_int(h["recordIndex"], 0, U32)
                and strict_int(h["subsecQ15"], 0, 65535)
                and strict_int(h["flags"], 0, 255), "selected header")
        return Header(h["unix"], h["recordIndex"], h["subsecQ15"], h["flags"])
    except (AuditError, ValueError, UnicodeError, TypeError, KeyError, RecursionError):
        return None


def available_tables(db: sqlite3.Connection) -> dict[str, bool]:
    result = {}
    for table, required in TABLE_COLUMNS.items():
        row = db.execute("SELECT type FROM sqlite_master WHERE name=?", (table,)).fetchone()
        result[table] = row is not None
        if row is not None:
            require(row[0] == "table", "unexpected evidence object type")
            cols = {r[1] for r in db.execute(f"PRAGMA table_info({table})")}
            require(required <= cols, "unsupported evidence schema")
    require(result["history_sample"], "selected history schema unavailable")
    return result


def recorded_receipts(db: sqlite3.Connection, tables: dict[str, bool], counts: Counter):
    """Latest saved, digest-matched receipt/registry labels; not wire authentication.

    A missing, dirty, malformed or unbound receipt never upgrades any record.
    The stored receipt is per-device latest only, not a complete historical log.
    Content/hash equality is corroboration of stored metadata, not proof the
    physical device emitted a particular row or the band acknowledged a burst.
    """
    result: dict[str, set[bytes]] = {}
    if not tables["history_burst_receipt"]:
        return result
    total_digests = 0
    seen_sources = set()
    query = """
        SELECT CASE WHEN typeof(device)='text' AND length(CAST(device AS BLOB)) <= 128 THEN device END,
               CASE WHEN typeof(payload)='blob' AND length(payload) <= ? THEN payload END,
               CASE WHEN typeof(recovery_pending)='integer' THEN recovery_pending END
        FROM history_burst_receipt LIMIT ?
    """
    for i, (source, payload, pending) in enumerate(
            db.execute(query, (MAX_RECEIPT_BYTES, MAX_RECEIPTS + 1)), 1):
        require(i <= MAX_RECEIPTS, "receipt count bound")
        counts["latest_rows"] += 1
        if source_label(source):
            require(source not in seen_sources, "duplicate receipt source")
            seen_sources.add(source)
        try:
            require(source_label(source) and type(pending) is int and pending in (0, 1),
                    "invalid receipt identity")
            receipt = strict_json(payload)
            require(isinstance(receipt, dict) and receipt["device"] == source
                    and safe_capture_name(receipt["capture"])
                    and isinstance(receipt["link"], str)
                    and strict_int(receipt["epoch"], 1, 2**64 - 1)
                    and type(receipt["unboundedGaps"]) is bool, "receipt identity shape")
            uuid.UUID(receipt["link"])
            end = b64(receipt["end"])
            require(21 <= len(end) <= 65536 and end[0] == 0x31 and end[2] == 2,
                    "receipt END shape")
            count = struct.unpack_from("<I", end, 9)[0]
            digests = receipt["frameDigests"]
            require(isinstance(digests, list) and 1 <= count <= MAX_SECOND_ROWS
                    and len(digests) == count, "receipt declared frame count")
            raw_digests = [b64(d, 32) for d in digests]
            require(raw_digests == sorted(set(raw_digests)), "duplicate or unordered receipt digests")
            # Swift Codable may encode non-string dictionary keys as an
            # alternating array. Restrict positive corroboration to no gaps:
            # a clean latest receipt with historical reconciled gaps is excluded
            # rather than incorrectly treating its archive candidates as wire.
            gap_shape = receipt["gaps"]
            require(isinstance(gap_shape, (dict, list)), "invalid receipt gaps")
        except (AuditError, ValueError, TypeError, KeyError, UnicodeError, struct.error, RecursionError):
            counts["malformed"] += 1
            continue
        total_digests += len(raw_digests)
        require(total_digests <= MAX_TOTAL_DIGESTS, "receipt digest budget")
        if pending or receipt["unboundedGaps"] or gap_shape:
            counts["pending_or_gap_bearing"] += 1
            continue
        if not tables["capture_inventory"]:
            counts["registry_unavailable"] += 1
            continue
        row = db.execute(
            "SELECT CASE WHEN typeof(source)='text' AND length(CAST(source AS BLOB)) <= 128 THEN source END, "
            "source_confidence COLLATE BINARY = 'explicit_runtime', "
            "last_error IS NULL OR last_error COLLATE BINARY = '' "
            "FROM capture_inventory WHERE filename COLLATE BINARY = ? LIMIT 2", (receipt["capture"],)).fetchall()
        if len(row) != 1 or row[0] != (source, 1, 1):
            counts["unbound_registry"] += 1
            continue
        counts["recorded_clean_registry_bound"] += 1
        # A correctly shaped latest receipt may coexist with source-conflict
        # evidence; the caller retains those conflicts without promotion.
        result[source] = set(raw_digests)
    return result


def row_streams(db: sqlite3.Connection, tables: dict[str, bool], start: int, end: int, max_rows: int):
    queries = {
        "history_sample": (
            "selected", "SELECT CASE WHEN typeof(unix)='integer' THEN unix END, "
            "CASE WHEN typeof(payload)='blob' AND length(payload) <= ? THEN payload END "
            "FROM history_sample WHERE unix >= ? AND unix < ? ORDER BY unix LIMIT ?",
            (MAX_SELECTED_BYTES, start, end, max_rows + 1)),
        "revision_evidence": (
            "primary", "SELECT CASE WHEN typeof(epoch)='integer' THEN epoch END, "
            "CASE WHEN typeof(source)='text' AND length(CAST(source AS BLOB)) <= 128 THEN source END,"
            "CASE WHEN typeof(sequence)='integer' THEN sequence END,"
            "CASE WHEN typeof(subsec)='integer' THEN subsec END,"
            "CASE WHEN typeof(payload)='blob' AND length(payload)=112 THEN payload END,"
            "CASE WHEN typeof(provenance)='text' AND provenance COLLATE BINARY='runtime' THEN 'runtime' "
            "WHEN typeof(provenance)='text' AND provenance COLLATE BINARY='inferred_anchor' THEN 'inferred_anchor' END "
            "FROM revision_evidence WHERE revision=18 AND epoch >= ? AND epoch < ? ORDER BY epoch LIMIT ?",
            (start, end, max_rows + 1)),
        "revision_evidence_conflict": (
            "conflict", "SELECT CASE WHEN typeof(epoch)='integer' THEN epoch END, "
            "CASE WHEN typeof(source)='text' AND length(CAST(source AS BLOB)) <= 128 THEN source END,"
            "CASE WHEN typeof(sequence)='integer' THEN sequence END,"
            "CASE WHEN typeof(subsec)='integer' THEN subsec END,"
            "CASE WHEN typeof(conflicting_payload)='blob' AND length(conflicting_payload)=112 THEN conflicting_payload END,"
            "CASE WHEN typeof(first_payload_sha256)='text' AND length(CAST(first_payload_sha256 AS BLOB))=64 THEN first_payload_sha256 END,"
            "CASE WHEN typeof(conflicting_payload_sha256)='text' AND length(CAST(conflicting_payload_sha256 AS BLOB))=64 THEN conflicting_payload_sha256 END "
            "FROM revision_evidence_conflict WHERE revision=18 AND packet_type=47 "
            "AND epoch >= ? AND epoch < ? ORDER BY epoch LIMIT ?", (start, end, max_rows + 1)),
        "history_sequence_evidence": (
            "sequence", "SELECT CASE WHEN typeof(unix)='integer' THEN unix END, "
            "CASE WHEN typeof(device)='text' AND length(CAST(device AS BLOB)) <= 128 THEN device END,"
            "CASE WHEN typeof(sequence)='integer' THEN sequence END,"
            "CASE WHEN typeof(inner)='blob' AND length(inner)=112 THEN inner END "
            "FROM history_sequence_evidence WHERE unix >= ? AND unix < ? ORDER BY unix LIMIT ?", (start, end, max_rows + 1)),
    }

    def tagged(kind, cursor):
        prior = start
        for unix, *rest in cursor:
            require(strict_int(unix, start, end - 1) and unix >= prior, "noninteger or unordered evidence timestamp")
            prior = unix
            yield unix, kind, rest

    return [tagged(kind, db.execute(sql, args))
            for table, (kind, sql, args) in queries.items() if tables[table]]


def second_census(unix: int, rows, receipts, counts: Counter) -> None:
    selected = []
    primary: dict[Observation, set[str]] = defaultdict(set)
    conflicts = set()
    pending_conflicts = []
    sequence = set()
    invalid = False
    for _, kind, row in rows:
        counts["rows_" + kind] += 1
        if kind == "selected":
            selected.append(selected_header(unix, row[0]))
        elif kind == "primary":
            src, seq, phase, raw, provenance = row
            entry = observation(src, unix, seq, phase, raw) if strict_int(phase, 0, 65535) else None
            if entry is None:
                counts["invalid_primary_rows"] += 1
                invalid = True
                continue
            state = provenance if provenance in ("runtime", "inferred_anchor") else "unknown"
            primary[entry].add(state)
            counts["primary_" + state] += 1
        elif kind == "conflict":
            src, seq, phase, raw, first_hash, clash_hash = row
            entry = observation(src, unix, seq, phase, raw) if strict_int(phase, 0, 65535) else None
            if (entry is None or not isinstance(first_hash, str) or not HEX64.fullmatch(first_hash)
                    or not isinstance(clash_hash, str) or not HEX64.fullmatch(clash_hash)
                    or entry.wire_hash.hex() != clash_hash or first_hash == clash_hash):
                counts["malformed_conflict_rows"] += 1
                invalid = True
                continue
            pending_conflicts.append((entry, bytes.fromhex(first_hash)))
        elif kind == "sequence":
            src, seq, raw = row
            entry = observation(src, unix, seq, None, raw)
            if entry is None:
                counts["invalid_sequence_rows"] += 1
                invalid = True
                continue
            sequence.add(entry)
    # A conflict is preserved separately even though not a primary winner.
    # If its first-payload linkage is missing, report it and do not silently
    # treat the second as clean source-scoped proof.
    primary_links = {(p.source, p.header.unix, p.header.sequence, p.header.subsec, p.wire_hash)
                     for p in primary}
    for entry, first_hash in pending_conflicts:
        # The production conflict identity excludes flags; compare exact
        # source, unix, sequence, subsec and hash, not unrelated header flags.
        linked = (entry.source, entry.header.unix, entry.header.sequence, entry.header.subsec,
                  first_hash) in primary_links
        conflicts.add(entry)
        counts["linked_conflict_rows" if linked else "unlinked_conflict_rows"] += 1
        invalid |= not linked
    all_entries = set(primary) | conflicts | sequence
    runtime = {entry for entry, states in primary.items() if states == {"runtime"}}
    # A duplicated or conflicting provenance label is never upgraded.
    nonruntime = set(primary) - runtime
    counts["distinct_source_header_wire_variants"] += len(all_entries)
    counts["distinct_runtime_labeled_variants"] += len(runtime)
    counts["distinct_nonruntime_primary_variants"] += len(nonruntime)
    counts["distinct_conflict_variants"] += len(conflicts)
    counts["distinct_sequence_variants"] += len(sequence)
    counts["sequence_matches_runtime_exact"] += len(sequence & runtime)
    counts["sequence_matches_nonruntime_exact"] += len(sequence & nonruntime)
    counts["sequence_without_primary_exact"] += len(sequence - set(primary))
    counts["runtime_variants_with_recorded_receipt_digest"] += sum(
        entry.wire_hash in receipts.get(entry.source, ()) for entry in runtime)
    # Strongest *recorded* corroboration available: exact digest in both
    # source-specific durable sequence table and clean latest receipt registry.
    counts["runtime_variants_with_both_recorded_links"] += sum(
        entry in sequence and entry.wire_hash in receipts.get(entry.source, ())
        for entry in runtime)
    # No aggregate counts below imply a selected row's physical origin.
    if invalid:
        counts["seconds_with_malformed_or_unlinked_evidence"] += 1
    if all_entries:
        counts["seconds_with_valid_source_hash_evidence"] += 1
        sources = {entry.source for entry in all_entries}
        hashes = defaultdict(set)
        for entry in all_entries:
            hashes[entry.wire_hash].add(entry.source)
        if len(sources) > 1:
            counts["seconds_with_multiple_recorded_sources"] += 1
            if any(len(s) > 1 for s in hashes.values()):
                counts["seconds_with_same_wire_hash_across_sources"] += 1
            if len(hashes) > 1:
                counts["seconds_with_different_wire_hashes_and_multiple_sources"] += 1
        by_identity = defaultdict(set)
        for entry in all_entries:
            by_identity[entry.source, entry.header.sequence, entry.header.subsec].add(entry.wire_hash)
        if conflicts or any(len(hashes) > 1 for hashes in by_identity.values()):
            counts["seconds_with_same_source_identity_conflict"] += 1
    if not selected:
        if all_entries:
            counts["source_evidence_seconds_without_selected_row"] += 1
        return
    # The global archive has exactly one key per second. A malformed duplicate
    # is withheld; a header-only match never becomes a full payload or owner match.
    require(len(selected) == 1, "duplicate global selected row")
    counts["global_selected_rows"] += 1
    counts["global_selected_physical_owner_unverified"] += 1
    h = selected[0]
    if h is None:
        counts["selected_header_invalid"] += 1
        return
    matching = {e for e in all_entries if e.header == h}
    if not matching:
        counts["selected_header_no_recorded_match"] += 1
    else:
        sources = {e.source for e in matching}
        counts["selected_header_one_recorded_source_only" if len(sources) == 1
               else "selected_header_multiple_recorded_sources"] += 1
        if len({e.wire_hash for e in matching}) > 1:
            counts["selected_header_multiple_wire_variants"] += 1
        if not matching & runtime:
            counts["selected_header_only_nonruntime_or_sequence_or_conflict"] += 1


def snapshot_signature(path: Path):
    st = path.lstat()
    require(stat.S_ISREG(st.st_mode) and not stat.S_ISLNK(st.st_mode), "standalone regular snapshot required")
    for suffix in ("-wal", "-shm", "-journal"):
        require(not os.path.lexists(str(path) + suffix), "SQLite sidecar present; use a closed verified standalone snapshot")
    return st.st_dev, st.st_ino, st.st_size, st.st_mtime_ns


def audit(path: Path, start: int, end: int, *, max_rows: int = MAX_ROWS) -> dict:
    require(strict_int(start, 1, U32) and strict_int(end, start + 1, U32 + 1)
            and end - start <= MAX_WINDOW_SECONDS, "invalid bounded audit interval")
    require(strict_int(max_rows, 1, MAX_ROWS), "invalid row budget")
    path = path.absolute()
    before = snapshot_signature(path)
    with closing(sqlite3.connect(path.as_uri() + "?mode=ro&immutable=1", uri=True)) as db:
        db.execute("PRAGMA query_only=ON")
        db.execute("PRAGMA trusted_schema=OFF")
        # SQLite can use bounded temporary sorting for source-first indexes;
        # keep it file-backed rather than materializing a full Python ledger.
        db.execute("PRAGMA temp_store=FILE")
        ticks = 0

        def progress():
            nonlocal ticks
            ticks += 1
            return ticks > MAX_SQL_TICKS

        db.set_progress_handler(progress, 1000)
        tables = available_tables(db)
        receipt_counts = Counter()
        receipts = recorded_receipts(db, tables, receipt_counts)
        counts = Counter()
        total = 0
        for unix, group in groupby(heapq.merge(
                *row_streams(db, tables, start, end, max_rows), key=lambda row: row[0]), key=lambda row: row[0]):
            bounded = []
            selected_seen = False
            for entry in group:
                total += 1
                require(total <= max_rows and len(bounded) < MAX_SECOND_ROWS, "observation budget exceeded")
                if entry[1] == "selected":
                    # A non-STRICT or malformed schema can contain duplicate
                    # selected rows. Reject immediately, before accumulating
                    # multiple (potentially large) selected JSON payloads.
                    require(not selected_seen, "duplicate global selected row")
                    selected_seen = True
                bounded.append(entry)
            second_census(unix, bounded, receipts, counts)
        db.set_progress_handler(None, 0)
    require(snapshot_signature(path) == before, "snapshot changed during audit")
    # Deliberately no timestamps, source labels, filenames, raw hashes, values,
    # or pointers to individual records. Zeroes aren't a missing-table claim.
    return {
        "format": "STRAP_SOURCE_SCOPED_V18_SHADOW_V1",
        "available_tables": tables,
        "rows_examined": total,
        "recorded_latest_receipts": dict(sorted(receipt_counts.items())),
        "counts": dict(sorted(counts.items())),
        "scope": ("Exact raw V18 byte-hash and recorded source identity census; latest saved receipt/registry "
                  "metadata corroboration only. Selected rows are header-only candidates, never full payload "
                  "matches or physical ownership. No source assignment, metrics, BLE action, accuracy score "
                  "or database change; absent table is not a zero observation."),
    }


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("snapshot", type=Path, help="private closed standalone history.sqlite copy")
    parser.add_argument("--from-unix", required=True, type=int, dest="start")
    parser.add_argument("--until-unix", required=True, type=int, dest="end")
    parser.add_argument("--max-rows", type=int, default=MAX_ROWS)
    args = parser.parse_args()
    try:
        report = audit(args.snapshot, args.start, args.end, max_rows=args.max_rows)
    except (AuditError, OSError, sqlite3.Error, ValueError, UnicodeError, RecursionError, OverflowError):
        parser.exit(1, "Local V18 evidence census withheld. Check snapshot, schema, interval or budget. No partial report emitted.\n")
    print(json.dumps(report, indent=2, sort_keys=True))


if __name__ == "__main__":
    main()
