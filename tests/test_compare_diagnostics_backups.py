"""Aggregate backup delta is not a claim of sensor recovery."""
from contextlib import closing
import hashlib
import json
from pathlib import Path
import sqlite3
import struct
import tempfile
import unittest
from unittest.mock import patch
import zipfile

from tools.compare_diagnostics_backups import compare_backups
from tools.replay_production_archive import SCHEMA_SQL
from whoop.compact_capture import MAGIC, CHUNK, FRAME, encode_record
from whoop.framing import build_frame

UUID = "fd4b0005-cce1-4033-93ce-002d5875f58a"


def v18(second, index):
    result = bytearray(112)
    result[:2] = bytes([0x2F, 18])
    struct.pack_into("<IIH", result, 3, index, second, 0)
    return bytes(result)


def v21(second, index):
    result = bytearray(1232)
    result[:2] = bytes([0x2F, 21])
    struct.pack_into("<IIH", result, 3, index, second, 0)
    struct.pack_into("<H", result, 16, 100)
    struct.pack_into("<H", result, 622, 100)
    return bytes(result)


def build_db(path, rows, rr_rows, sources=(), revision_rows=()):
    # A connection context manages transactions, not connection lifetime.
    # Close explicitly before ZIP reads and Windows temporary-directory cleanup.
    with closing(sqlite3.connect(path)) as conn, conn:
        conn.execute("CREATE TABLE history_sample(unix INTEGER PRIMARY KEY, payload BLOB NOT NULL)")
        conn.execute("CREATE TABLE live_rr_record(source_id TEXT PRIMARY KEY, unix INTEGER NOT NULL, payload BLOB NOT NULL)")
        conn.executescript(SCHEMA_SQL)
        conn.executemany("INSERT INTO history_sample VALUES (?,?)", rows)
        conn.executemany("INSERT INTO live_rr_record VALUES (?,?,?)", rr_rows)
        conn.executemany("INSERT INTO capture_inventory(filename,source,source_confidence) VALUES (?,?,?)", sources)
        conn.executemany("INSERT INTO revision_evidence VALUES (?,?,?,?,?,?)", revision_rows)


def write_zip(path, db, captures):
    with zipfile.ZipFile(path, "w", compression=zipfile.ZIP_DEFLATED) as archive:
        archive.write(db, "history.sqlite")
        for name, contents in captures.items():
            archive.writestr(name, contents)


def sha(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def jsonl_frame(inner):
    return (json.dumps({"uuid": UUID, "chunk": build_frame(inner).hex()}) + "\n").encode()


class BackupDeltaTests(unittest.TestCase):
    @patch("tools.compare_diagnostics_backups.MIN_FREE_BYTES", 0)
    @patch("tools.compare_diagnostics_backups.MAX_CAPTURE_BYTES", 1024**2)
    def test_exact_key_delta_and_strict_selected_capture_scope(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            old_db, new_db = root / "old.sqlite", root / "new.sqlite"
            old_zip, new_zip = root / "old.zip", root / "new.zip"
            base = 1_769_000_000
            kept = v21(base + 1, 20)
            missing = v21(base + 2, 21)
            build_db(old_db, [(base, b"old"), (base + 4, b"gone")],
                     [("old-rr", base, b"old")])
            build_db(new_db, [(base, b"updated"), (base + 1, b"recovered"), (base + 5, b"new")],
                     [("old-rr", base, b"new"), ("new-rr", base + 5, b"new")],
                     sources=[("compact.strapcap", "private-band", "explicit_runtime")],
                     revision_rows=[("private-band", 21, base + 1, 0, 20, kept)])
            legacy = jsonl_frame(v18(base, 1))
            write_zip(old_zip, old_db, {"captures/unchanged.jsonl": legacy})
            compact = MAGIC + b"".join(
                encode_record(CHUNK, UUID, i, build_frame(inner)) +
                encode_record(FRAME, UUID, i, inner)
                for i, inner in enumerate((kept, missing))
            )
            asserted = json.dumps({"frame": {"uuid": UUID, "inner": missing.hex()}}).encode() + b"\n"
            write_zip(new_zip, new_db, {
                "captures/unchanged.jsonl": legacy,
                "captures/compact.strapcap": compact,
                "captures/new.jsonl": jsonl_frame(v18(base + 2, 2)) + asserted,
                "ignored/not-a-capture.jsonl": legacy,
            })
            before = [sha(p) for p in (old_zip, new_zip)]
            report = compare_backups(old_zip, new_zip, work_parent=root)
            self.assertEqual(before, [sha(p) for p in (old_zip, new_zip)])
            self.assertEqual(report["history_sample"], {
                "status": "compared", "old_rows": 2, "new_rows": 3, "net_rows": 1,
                "new_keys": 2, "old_keys_absent": 1, "shared_keys_changed": 1,
                "new_keys_inside_old_time_span": 1,
            })
            self.assertEqual(report["live_rr_record"]["new_keys"], 1)
            self.assertEqual(report["live_rr_record"]["shared_keys_changed"], 1)
            capture = report["capture_delta"]
            self.assertEqual(capture["selected_files"], 2)
            self.assertEqual(capture["completed_files"], 2)
            self.assertEqual(capture["coverage_status"], "selected_scope_replayed")
            self.assertEqual(capture["formats_replayed"], {".jsonl": 1, ".strapcap": 1})
            self.assertEqual(capture["v18_distinct_epochs_absent"], 1)
            self.assertEqual(capture["recovered_or_inserted_rows"], 0)
            v21_result = capture["per_revision_observations_not_unique_records"][21]
            self.assertEqual(v21_result["exact_payload_present"], 1)
            self.assertEqual(v21_result["exact_payload_absent"], 1)
            self.assertEqual(v21_result["not_independently_verified"], 1)
            self.assertNotIn("private-band", json.dumps(report))

    @patch("tools.compare_diagnostics_backups.MIN_FREE_BYTES", 0)
    @patch("tools.compare_diagnostics_backups.MAX_CAPTURE_BYTES", 1024**2)
    def test_torn_compact_container_cannot_complete_delta_scope(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            db = root / "history.sqlite"
            build_db(db, [], [])
            old_zip, new_zip = root / "old.zip", root / "new.zip"
            write_zip(old_zip, db, {})
            entry = encode_record(CHUNK, UUID, 0, build_frame(v18(1_769_000_000, 1)))
            write_zip(new_zip, db, {"captures/damaged.strapcap": MAGIC + entry[:-1]})
            report = compare_backups(old_zip, new_zip, work_parent=root)
            self.assertEqual(report["capture_delta"]["coverage_status"], "partial")
            self.assertEqual(report["capture_delta"]["completed_files"], 0)
            self.assertEqual(report["capture_delta"]["errors"]["unreadable_or_invalid_capture_files"], 1)


if __name__ == "__main__":
    unittest.main()
