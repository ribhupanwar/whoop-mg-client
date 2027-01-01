"""Research-only, private R21 wire-to-storage content reconciliation."""
from __future__ import annotations
import argparse
from collections import Counter, defaultdict
from contextlib import closing
import hashlib
import json
from pathlib import Path, PurePosixPath
import shutil
import sqlite3
import struct
import tempfile
import zipfile

LIMIT = 250000
CONFIDENCE = {"explicit_runtime", "owner_confirmed_same_band"}


def need(condition, message):
    if not condition:
        raise ValueError(message)


def identity(body):
    if not isinstance(body, bytes) or not 13 <= len(body) <= 4096 or body[:2] not in (b"\x2b\x15", b"\x2f\x15"):
        return None
    seq, epoch, sub = struct.unpack_from("<IIH", body, 3)
    return epoch, sub, seq


def source_candidate(row, size, basename_count):
    # Archive inventory is evidence of a recorded association, not independent
    # authentication of the capture's bytes or physical device.
    if row is None or basename_count != 1:
        return None
    source, confidence, file_size = row
    if confidence not in CONFIDENCE or type(file_size) is not int or file_size != size:
        return None
    if not isinstance(source, str) or not source or len(source.encode("utf-8")) > 128 or "\0" in source:
        return None
    return source


class Reconcile:
    def __init__(self, db):
        self.primary = defaultdict(set)
        self.conflict = defaultdict(set)
        self.db_counts = Counter(revision_evidence_rows=0, revision_evidence_conflict_rows=0)
        self.inventory = {}
        self.raw = Counter()
        self.counts = Counter()
        db.execute("PRAGMA query_only=ON")
        tables = {x[0] for x in db.execute("SELECT name FROM sqlite_master WHERE type='table'")}
        need({"revision_evidence", "revision_evidence_conflict"} <= tables, "required raw/conflict tables missing")
        for name, index, column in (("revision_evidence", self.primary, "payload"),
                                    ("revision_evidence_conflict", self.conflict, "conflicting_payload")):
            sql = f"SELECT source,epoch,subsec,sequence,{column} FROM {name} WHERE revision=21"
            for src, ep, sub, seq, body in db.execute(sql):
                self.db_counts[name + "_rows"] += 1
                need(sum(self.db_counts[k] for k in ("revision_evidence_rows", "revision_evidence_conflict_rows")) <= LIMIT, "stored row cap")
                need(isinstance(src, str) and bool(src) and identity(body) == (ep, sub, seq), "stored R21 identity mismatch")
                need(all(type(v) is int for v in (ep, sub, seq)), "noninteger stored key")
                index[(ep, sub, seq, body)].add(src)
        if "capture_inventory" in tables:
            for name, src, confidence, size in db.execute("SELECT filename,source,source_confidence,file_size FROM capture_inventory"):
                need(len(self.inventory) < 100000 and name not in self.inventory, "inventory bound/duplicate")
                self.inventory[name] = (src, confidence, size)
        self.summary_present = "imu_second_summary" in tables
        self.summary_keys = set()
        if self.summary_present:
            for src, ep in db.execute("SELECT source,unix FROM imu_second_summary"):
                need(len(self.summary_keys) < LIMIT and isinstance(src, str) and type(ep) is int, "summary key bound/schema")
                self.summary_keys.add((src, ep))
        self.db_counts["primary_source_key_count"] = len({s for sources in self.primary.values() for s in sources})
        self.db_counts["conflict_source_key_count"] = len({s for sources in self.conflict.values() for s in sources})
        self.db_counts["imu_summary_table_present"] = self.summary_present
        self.db_counts["imu_summary_rows"] = len(self.summary_keys) if self.summary_present else None

    def observe(self, body, source=None):
        self.counts["wire_occurrences"] += 1
        key = identity(body)
        if key is None:
            self.counts["invalid_body_occurrences"] += 1
            return
        if source is not None:
            self.counts["inventory_labeled_occurrences"] += 1
        else:
            self.counts["unattributed_occurrences"] += 1
        k = (source, body)
        need(k in self.raw or len(self.raw) < LIMIT, "distinct raw body cap")
        self.raw[k] += 1

    def report(self):
        # Full body bytes are used internally, not exposed (including digests).
        bodies = {body for _, body in self.raw}
        neutral = {body[1:] for body in bodies}
        # Both transports can have different source sets; union, never overwrite.
        known_primary = defaultdict(set)
        for (ep, sub, seq, body), sources in self.primary.items():
            known_primary[(ep, sub, seq, body[1:])].update(sources)
        known_conflict = defaultdict(set)
        for (ep, sub, seq, body), sources in self.conflict.items():
            known_conflict[(ep, sub, seq, body[1:])].update(sources)
        storage_keys = defaultdict(set)
        conflict_seconds = {(s, ep) for (ep, _, _, _), sources in self.conflict.items() for s in sources}
        for index in (self.primary, self.conflict):
            for (ep, sub, seq, _), sources in index.items():
                storage_keys[(ep, sub, seq)].update(sources)
        disposition = Counter()
        global_disposition = Counter()
        attributed_summary = set()
        labeled_primary_conflict_seconds = set()
        multi_source = 0
        for body in bodies:
            key = identity(body)
            exact = self.primary.get((*key, body), set())
            equiv = known_primary.get((*key, body[1:]), set())
            conflict = known_conflict.get((*key, body[1:]), set())
            multi_source += int(len(equiv | conflict) > 1)
            if exact:
                cat = "primary_exact"
            elif equiv:
                cat = "primary_transport_neutral_only"
            elif conflict:
                cat = "conflict_content_only"
            elif key in storage_keys:
                cat = "same_header_different_content"
            else:
                cat = "header_absent"
            global_disposition[cat] += 1
        for (source, body), count in self.raw.items():
            key = identity(body)
            if source is None:
                disposition["unattributed_distinct_bodies"] += 1
                continue
            exact = self.primary.get((*key, body), set())
            equiv = known_primary.get((*key, body[1:]), set())
            conflict = known_conflict.get((*key, body[1:]), set())
            if source in exact:
                cat = "primary_exact"
            elif source in equiv:
                cat = "primary_transport_neutral_only"
            elif source in conflict:
                cat = "conflict_content_only"
            elif source in storage_keys.get(key, set()):
                cat = "same_header_different_content"
            elif exact or equiv or conflict:
                cat = "other_source_content_only"
            else:
                cat = "header_absent_for_labeled_source"
            disposition[cat] += 1
            if cat in ("primary_exact", "primary_transport_neutral_only"):
                second = (source, key[0])
                if second in self.summary_keys:
                    attributed_summary.add(second)
                if second in conflict_seconds:
                    labeled_primary_conflict_seconds.add(second)
        stored_exact = sum(len(sources) for (_, _, _, body), sources in self.primary.items() if body in bodies)
        stored_equiv = sum(len(sources) for (_, _, _, body), sources in self.primary.items() if body[1:] in neutral)
        return {"raw": {**self.counts,
                        "distinct_full_bodies": len(bodies),
                        "distinct_transport_neutral_bodies": len(neutral),
                        "repeated_full_body_occurrences": sum(self.raw.values()) - len(bodies),
                        "distinct_source_label_body_pairs": len(self.raw)},
                "database": {**self.db_counts, "primary_rows_with_exact_wire_content": stored_exact,
                             "primary_rows_with_transport_neutral_wire_content_including_exact": stored_equiv},
                "distinct_wire_bodies_matching_multiple_storage_sources": multi_source,
                "matched_labeled_source_seconds_with_recorded_conflict": len(labeled_primary_conflict_seconds),
                "source_neutral_distinct_body_disposition": dict(global_disposition),
                "inventory_labeled_pair_disposition": dict(disposition),
                "matched_labeled_source_seconds_with_summary_row": len(attributed_summary) if self.summary_present else None,
                "scope": "Byte equality, not unique physical observations. Source labels are recorded inventory associations with matching unique basename and size, not independently authenticated. No missing-data loss, usable waveform, consumer execution or classification inferred."}


def run_archive(path, temp_dir=None):
    from tools.research.wad_raw_overlap_v51 import (FORMATS, scan_records, json_records, compact_records, member_ok, digest_file)
    from tools.research.wad_reference_archive_v47 import member, copy_member, DB_LIMIT, RESERVE
    with open(path, "rb") as handle, tempfile.TemporaryDirectory(prefix="strap_r21_private_", dir=temp_dir) as temp:
        sha = digest_file(handle)
        with zipfile.ZipFile(handle) as archive:
            info = member(archive, "history.sqlite", DB_LIMIT)
            need(not any(x.filename in ("history.sqlite-wal", "history.sqlite-shm", "history.sqlite-journal") for x in archive.infolist()), "SQLite sidecars present")
            need(shutil.disk_usage(temp).free >= info.file_size + RESERVE, "temporary storage bound")
            dbpath = Path(temp) / "history.sqlite"
            copy_member(archive, info, dbpath)
            with closing(sqlite3.connect(dbpath.resolve().as_uri() + "?mode=ro", uri=True)) as db:
                ledger = Reconcile(db)
                files = [x for x in archive.infolist() if x.filename.startswith("captures/") and PurePosixPath(x.filename).suffix.lower() in FORMATS and x.file_size > 0]
                need(files and len(files) <= 10000 and len({x.filename for x in files}) == len(files), "capture inventory bound")
                need(sum(x.file_size for x in files) <= 8 * 1024**3, "capture size bound")
                names = Counter(PurePosixPath(x.filename).name for x in files)
                counts, selected = Counter(), Counter()
                for item in files:
                    member_ok(item, 512 * 1024**2)
                    name = PurePosixPath(item.filename).name
                    fmt = PurePosixPath(item.filename).suffix.lower()
                    src = source_candidate(ledger.inventory.get(name), item.file_size, names[name])
                    ledger.counts["inventory_labeled_capture_files" if src else "unattributed_capture_files"] += 1
                    with archive.open(item) as stream:
                        records = compact_records(stream) if fmt == ".strapcap" else json_records(stream)
                        c, _, _ = scan_records(records, [], observe_r21=lambda body: ledger.observe(body, src))
                    counts.update(c)
                    selected[fmt] += 1
                clean = not any(counts[k] for k in ("broken_records", "wire_crc_or_length_failures", "unsupported_formats", "wire_dropped_bytes", "incomplete_wire_tail_bytes"))
                need(ledger.counts["wire_occurrences"] == counts["r21_wire_occurrences"], "wire occurrence mismatch")
                counts.pop("r21_outside_positive_intervals", None)  # No vendor intervals queried here.
                return {"format": "STRAP_R21_RECONCILE_V54", "diagnostics_zip_sha256": sha,
                        "replayed_files": dict(selected), "strict_selected_streams_clean": clean,
                        "wire_integrity": dict(counts), **ledger.report()}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("diagnostics_zip")
    parser.add_argument("--temp-dir")
    args = parser.parse_args()
    try:
        report = run_archive(args.diagnostics_zip, args.temp_dir)
    except (OSError, ValueError, sqlite3.Error, zipfile.BadZipFile, RuntimeError, EOFError):
        parser.exit(1, "Reconciliation failed; no aggregate emitted. Check schema and archive locally.\n")
    print(json.dumps(report, indent=2, sort_keys=True))
    return 0 if report["strict_selected_streams_clean"] else 2


if __name__ == "__main__":
    raise SystemExit(main())
