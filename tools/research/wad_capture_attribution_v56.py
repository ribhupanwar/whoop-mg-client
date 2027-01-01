"""Read-only capture inventory preflight. No ownership assignment or raw replay."""
import argparse
from collections import Counter
from contextlib import closing
import json
from pathlib import Path, PurePosixPath
import re
import shutil
import sqlite3
import tempfile
import zipfile

LIMIT = 100000
KNOWN = {"explicit_runtime", "owner_confirmed_same_band", "verified_registry"}
LEGACY = re.compile(r"capture-\d{8}-\d{6}-[0-9a-fA-F]{8}(?:-[0-9a-fA-F]{4}){3}-[0-9a-fA-F]{12}\.jsonl")


def require(ok, msg):
    if not ok:
        raise ValueError(msg)


def category(row, size, copies):
    if copies != 1:
        return "ambiguous_basename"
    if row is None:
        return "inventory_entry_absent"
    source, confidence, registered_size = row[:3]
    if not isinstance(source, str) or not source or len(source.encode("utf-8")) > 128 or "\0" in source:
        return "source_absent_or_invalid"
    if confidence not in KNOWN:
        return "unrecognized_confidence"
    if type(registered_size) is not int or registered_size != size:
        return "recorded_size_mismatch"
    return "recorded_" + confidence


def census(db, members):
    db.execute("PRAGMA query_only=ON")
    tables = {x[0] for x in db.execute("SELECT name FROM sqlite_master WHERE type='table'")}
    required = {"capture_inventory", "revision_evidence", "revision_evidence_conflict", "history_sync_checkpoint"}
    presence = {name: name in tables for name in sorted(required)}
    require(len(members) <= 10000 and len({name for name, _ in members}) == len(members), "archive selection bound")
    bases = Counter(PurePosixPath(name).name for name, _ in members)
    if not presence["capture_inventory"]:
        return {"table_presence": presence, "inventory_available": False, "selected_files": len(members)}
    inventory = {}
    for row in db.execute("SELECT filename,source,source_confidence,file_size,revision_complete,status,unattributed_records FROM capture_inventory"):
        require(len(inventory) < LIMIT and row[0] not in inventory, "inventory bound")
        inventory[row[0]] = row[1:]
    counts, formats, states = Counter(), Counter(), Counter()
    legacy = Counter()
    seen = set()
    unmatched = 0
    for path, size in members:
        name = PurePosixPath(path).name
        row = inventory.get(name)
        result = category(row, size, bases[name])
        counts[result] += 1
        formats[(PurePosixPath(name).suffix.lower(), result)] += 1
        if row is not None and bases[name] == 1:
            seen.add(name)
            # All-revision replay counters; not R21 or unique-record counts.
            value = row[5]
            require(type(value) is int and value >= 0, "invalid replay counter")
            states[result] += value
        if LEGACY.fullmatch(name) and bases[name] == 1 and result in ("inventory_entry_absent", "source_absent_or_invalid"):
            legacy[result] += 1
        if result != "recorded_explicit_runtime" and result != "recorded_owner_confirmed_same_band":
            unmatched += 1
    checkpoint = None
    keys = set()
    if presence["history_sync_checkpoint"]:
        row = db.execute("SELECT device_identifier FROM history_sync_checkpoint WHERE id=1").fetchone()
        checkpoint = row[0] if row and isinstance(row[0], str) and row[0] else None
    for table in ("capture_inventory", "revision_evidence", "revision_evidence_conflict"):
        if presence[table]:
            for (key,) in db.execute(f"SELECT DISTINCT source FROM {table} WHERE source IS NOT NULL AND source != ''"):
                require(len(keys) < LIMIT, "source key bound")
                keys.add(key)
    return {"table_presence": presence, "inventory_available": True,
            "selected_files": len(members), "inventory_rows": len(inventory),
            "v54_excluded_file_count": unmatched, "file_categories": dict(counts),
            "by_format": {suffix: {reason: n for (fmt, reason), n in formats.items() if fmt == suffix}
                          for suffix in sorted({fmt for fmt, _ in formats})},
            "inventory_rows_not_uniquely_matched_to_selected_files": len(set(inventory) - seen),
            "all_revision_unattributed_replay_counter_by_category": dict(states),
            "legacy_filename_candidates_needing_owner_verification": dict(legacy),
            "distinct_recorded_source_keys": len(keys), "checkpoint_source_present": checkpoint is not None,
            "no_contradictory_recorded_source_keys": None if not all(presence.values()) or checkpoint is None else keys <= {checkpoint},
            "scope": "Recorded associations only; no capture ownership, closed-file mtime, payload match or backfill eligibility established. Counters cover all revisions and can overlap earlier runs. No R21 counts or source IDs emitted."}


def audit(path):
    from tools.research.wad_reference_archive_v47 import member, copy_member, DB_LIMIT, RESERVE
    with zipfile.ZipFile(path) as archive, tempfile.TemporaryDirectory(prefix="strap_attrib_") as temp:
        item = member(archive, "history.sqlite", DB_LIMIT)
        require(not any(x.filename in ("history.sqlite-wal", "history.sqlite-shm", "history.sqlite-journal") for x in archive.infolist()), "SQLite sidecars present")
        require(shutil.disk_usage(temp).free >= item.file_size + RESERVE, "insufficient disk space")
        target = Path(temp) / "history.sqlite"
        copy_member(archive, item, target)
        members = [(x.filename, x.file_size) for x in archive.infolist() if x.filename.startswith("captures/") and x.file_size > 0 and PurePosixPath(x.filename).suffix.lower() in (".jsonl", ".strapcap")]
        with closing(sqlite3.connect(target.resolve().as_uri() + "?mode=ro", uri=True)) as db:
            return {"format": "STRAP_CAPTURE_ATTRIBUTION_V56", **census(db, members)}


def self_test():
    groups = 0
    assert category(("s", "verified_registry", 12), 12, 1) == "recorded_verified_registry"; groups += 1
    assert category(("s", "explicit_runtime", 12), 13, 1) == "recorded_size_mismatch"; groups += 1
    assert category(None, 12, 2) == "ambiguous_basename"; groups += 1
    assert category((None, "unattributed", 12), 12, 1) == "source_absent_or_invalid"; groups += 1
    assert category(("s", "unknown", 12), 12, 1) == "unrecognized_confidence"; groups += 1
    with closing(sqlite3.connect(":memory:")) as db:
        db.executescript("CREATE TABLE capture_inventory(filename TEXT,source TEXT,source_confidence TEXT,file_size INTEGER,revision_complete INTEGER,status TEXT,unattributed_records INTEGER); CREATE TABLE revision_evidence(source TEXT); CREATE TABLE revision_evidence_conflict(source TEXT); CREATE TABLE history_sync_checkpoint(id INTEGER,device_identifier TEXT); INSERT INTO history_sync_checkpoint VALUES(1,'s'); INSERT INTO capture_inventory VALUES('a.jsonl','s','verified_registry',12,1,'completed',5); INSERT INTO revision_evidence VALUES('s');")
        report = census(db, [("captures/a.jsonl", 12), ("captures/b.strapcap", 13)])
        assert report["file_categories"] == {"recorded_verified_registry": 1, "inventory_entry_absent": 1}
        assert report["no_contradictory_recorded_source_keys"] is True and report["v54_excluded_file_count"] == 2
        assert report["all_revision_unattributed_replay_counter_by_category"] == {"recorded_verified_registry": 5}; groups += 1
        try:
            db.execute("DELETE FROM capture_inventory")
        except sqlite3.OperationalError:
            groups += 1
        else:
            raise AssertionError("write unexpectedly accepted")
    with closing(sqlite3.connect(":memory:")) as db:
        assert census(db, [("captures/a.jsonl", 12)])["inventory_available"] is False; groups += 1
    return groups


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("archive", nargs="?")
    parser.add_argument("--self-test", action="store_true")
    args = parser.parse_args()
    if args.self_test:
        print(json.dumps({"fixture_groups_passed": self_test()}))
        return
    if not args.archive:
        parser.error("archive required")
    try:
        print(json.dumps(audit(args.archive), indent=2, sort_keys=True))
    except (OSError, ValueError, RuntimeError, sqlite3.Error, zipfile.BadZipFile):
        parser.exit(1, "Attribution preflight failed. No aggregate emitted. Check archive/schema locally.\n")


if __name__ == "__main__":
    main()
