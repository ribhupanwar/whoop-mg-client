from contextlib import closing
from pathlib import Path
import sqlite3
import struct
import subprocess
import tempfile
import unittest
from unittest.mock import patch
import warnings
import zipfile

import wad_reference_archive_v47 as runner


class ArchiveTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.root = Path(self.tmp.name)
        self.whoop = self.root / "whoop.zip"
        self.diag = self.root / "diag.zip"
        self.csv = b"Workout start time,Workout end time,Cycle timezone\n2026-12-12 00:00:00,2026-12-12 00:00:01,UTC\n"
        with closing(sqlite3.connect(self.root / "fixture.sqlite")) as db:
            db.execute("create table fixture (n integer)")
        self.db = (self.root / "fixture.sqlite").read_bytes()
        self.make_archives()

    def make_archives(self, sidecar=False, bad_db=False, duplicate=False):
        with zipfile.ZipFile(self.whoop, "w") as z:
            z.writestr("workouts.csv", self.csv)
            z.writestr("../ignored.txt", "never extract")
            if duplicate:
                with warnings.catch_warnings():
                    warnings.simplefilter("ignore", UserWarning)
                    z.writestr("workouts.csv", self.csv)
        with zipfile.ZipFile(self.diag, "w") as z:
            z.writestr("history.sqlite", b"bad" if bad_db else self.db)
            if sidecar:
                z.writestr("history.sqlite-wal", b"wal")

    def prepare(self):
        out = self.root / "out"
        out.mkdir()
        return runner.prepare(self.whoop, self.diag, out)

    def test_exact_private_members(self):
        csv, db = self.prepare()
        self.assertEqual(csv.read_bytes(), self.csv)
        self.assertEqual(db.read_bytes(), self.db)
        self.assertFalse((self.root / "ignored.txt").exists())

    def test_sidecars_rejected(self):
        self.make_archives(sidecar=True)
        with self.assertRaises(ValueError):
            self.prepare()

    def test_duplicate_rejected(self):
        self.make_archives(duplicate=True)
        with self.assertRaises(ValueError):
            self.prepare()

    def test_bad_sqlite_header(self):
        self.make_archives(bad_db=True)
        with self.assertRaises(ValueError):
            self.prepare()

    def test_insufficient_disk(self):
        with patch.object(runner.shutil, "disk_usage", return_value=shutil_usage(1)):
            with self.assertRaises(ValueError):
                self.prepare()

    def test_orchestration_and_cleanup(self):
        original = (self.whoop.read_bytes(), self.diag.read_bytes())
        seen = []
        def fake(args, expected):
            if args[-1] == "--self-test":
                obj = {"fixture_groups_passed": 14, "sqlite_fixture": "passed"}
            else:
                csv, db = map(Path, args[2:4])
                self.assertEqual(csv.read_bytes(), self.csv)
                self.assertEqual(db.read_bytes(), self.db)
                seen.append(csv.parent)
                self.assertEqual(args[4:], ["Start", "End", "Zone"])
                obj = {"format": "STRAP_WAD_REFERENCE_COVERAGE_V45"}
            self.assertTrue(expected(obj))
            return obj
        with patch.object(runner, "invoke", side_effect=fake):
            report = runner.run(self.whoop, self.diag, self.root, ["Start", "End", "Zone"])
        self.assertEqual(report["format"], "STRAP_WAD_ARCHIVE_COVERAGE_V47")
        self.assertFalse(seen[0].exists())
        self.assertEqual(original, (self.whoop.read_bytes(), self.diag.read_bytes()))

    def test_real_node_sqlite_archive_replay(self):
        # Synthetic data only, exercises the exact checked-in V45 SQL and JS path.
        try:
            ready = subprocess.run(["node", "-e", "require('node:sqlite')"], capture_output=True)
        except FileNotFoundError:
            self.skipTest("Node unavailable")
        if ready.returncode:
            self.skipTest("node:sqlite unavailable")
        from datetime import datetime, timezone
        start = int(datetime(2026, 12, 12, tzinfo=timezone.utc).timestamp())
        self.csv = b"Workout start time,Workout end time,Cycle timezone\n2026-12-12 00:00:00,2026-12-12 00:00:20,UTC\n"
        fixture = self.root / "real.sqlite"
        with closing(sqlite3.connect(fixture)) as db:
            db.executescript("CREATE TABLE history_sample(unix INTEGER PRIMARY KEY,payload BLOB NOT NULL);CREATE TABLE revision_evidence(source TEXT,revision INTEGER,epoch INTEGER,subsec INTEGER,sequence INTEGER,payload BLOB);CREATE TABLE revision_evidence_conflict(source TEXT,revision INTEGER,epoch INTEGER,subsec INTEGER,sequence INTEGER);")
            for i in range(20):
                db.execute("INSERT INTO history_sample VALUES (?,?)", (start+i, b'{"heartRate":81}'))
                b = bytearray(1232)
                b[0:2] = bytes([43, 21])
                struct.pack_into("<IIH", b, 3, i, start+i, 0)
                b[13:20] = bytes([4, 100, 0, 100, 0, 3, 0])
                b[620:632] = bytes([100, 0, 100, 0, 5, 2, 0, 0, 0, 0, 0, 0])
                db.execute("INSERT INTO revision_evidence VALUES (?,?,?,?,?,?)", ("synthetic", 21, start+i, 0, i, bytes(b)))
                if i == 0:
                    b[0] = 47
                    db.execute("INSERT INTO revision_evidence VALUES (?,?,?,?,?,?)", ("synthetic", 21, start+i, 0, i, bytes(b)))
            db.execute("INSERT INTO revision_evidence_conflict VALUES (?,?,?,?,?)", ("synthetic", 21, start+9, 0, 9))
            db.commit()
        self.db = fixture.read_bytes()
        self.make_archives()
        result = runner.run(self.whoop, self.diag, self.root)
        coverage = result["coverage"]
        self.assertEqual(coverage["vendor_workout_intervals"], 1)
        self.assertEqual(coverage["hr_unscoped_availability"]["valid_hr_seconds"], 20)
        motion = coverage["motion_by_unverified_source_key"][0]
        self.assertEqual((motion["stored_rows"], motion["qualified_blocks"], motion["equivalent_duplicate_rows"], motion["ambiguous_seconds"], motion["disjoint_10_block_windows"]), (21, 19, 1, 1, 1))
        self.assertFalse(list(self.root.glob("strap_wad_private_*")))

    def test_cleanup_on_evaluator_failure(self):
        with patch.object(runner, "invoke", side_effect=[{"fixture_groups_passed": 14, "sqlite_fixture": "passed"}, ValueError("fixture error")]):
            with self.assertRaises(ValueError):
                runner.run(self.whoop, self.diag, self.root)
        self.assertFalse(list(self.root.glob("strap_wad_private_*")))


def shutil_usage(free):
    from collections import namedtuple
    return namedtuple("usage", "total used free")(free, 0, free)


if __name__ == "__main__":
    unittest.main()
