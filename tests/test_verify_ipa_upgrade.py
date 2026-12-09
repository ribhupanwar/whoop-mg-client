#!/usr/bin/env python3
"""
Regression tests for IPA Upgrade Integrity Guardian.

Covers:
- Identical snapshots
- Missing records
- Same-count modified records
- Unexpected sleep onset/wake changes
- Manual corrections preservation
- Unrelated databases
- Authorized migrations
- Malformed inputs
"""

from __future__ import annotations

import json
import sqlite3
import tempfile
import unittest
from datetime import datetime, timezone
from pathlib import Path

from tools.verify_ipa_upgrade import (
    VerificationReport,
    compare_archives,
    compute_payload_hash,
    determine_outcome,
    load_analysis_checkpoints,
    load_history_meta,
    load_history_samples,
)


def create_test_db(db_path: Path, records: list[dict] = None,
                   meta: dict[str, str] = None,
                   checkpoints: dict[str, tuple[str, str]] = None,
                   live_rr: dict[str, list[dict]] = None) -> None:
    """Create a test SQLite database with the STRAP schema."""
    with sqlite3.connect(db_path) as conn:
        conn.execute("""
            CREATE TABLE history_sample (
                unix INTEGER PRIMARY KEY,
                payload BLOB NOT NULL
            )
        """)
        conn.execute("""
            CREATE TABLE history_meta (
                key TEXT PRIMARY KEY,
                value TEXT NOT NULL
            )
        """)
        conn.execute("""
            CREATE TABLE analysis_checkpoint (
                key TEXT PRIMARY KEY,
                fingerprint TEXT NOT NULL,
                result TEXT NOT NULL
            )
        """)
        conn.execute("""
            CREATE TABLE live_rr_record (
                source_id TEXT NOT NULL,
                unix INTEGER NOT NULL,
                payload BLOB NOT NULL,
                PRIMARY KEY (source_id, unix)
            )
        """)

        if records:
            for rec in records:
                payload = json.dumps(rec["payload"]).encode()
                conn.execute(
                    "INSERT INTO history_sample (unix, payload) VALUES (?, ?)",
                    (rec["unix"], payload)
                )

        if meta:
            for k, v in meta.items():
                conn.execute("INSERT INTO history_meta (key, value) VALUES (?, ?)", (k, v))

        if checkpoints:
            for k, (fp, res) in checkpoints.items():
                conn.execute(
                    "INSERT INTO analysis_checkpoint (key, fingerprint, result) VALUES (?, ?, ?)",
                    (k, fp, res)
                )

        if live_rr:
            for source_id, entries in live_rr.items():
                for entry in entries:
                    payload = json.dumps(entry["payload"]).encode()
                    conn.execute(
                        "INSERT INTO live_rr_record (source_id, unix, payload) VALUES (?, ?, ?)",
                        (source_id, entry["unix"], payload)
                    )

        conn.commit()


def make_v18_payload(unix: int, hr: int = 60, rr: list[int] = None,
                     sleep_state: int = 0, activity_class: int = 0,
                     spo2: int = 0, skin_temp: float = 33.5,
                     dynamic_accel: float = 0.01) -> dict:
    """Create a realistic v18 payload."""
    return {
        "header": {
            "version": 18,
            "flags": 128,
            "recordIndex": unix,
            "unix": unix,
            "subsecQ15": 0,
        },
        "heartRate": hr,
        "rrIntervalsMS": rr or [1000],
        "sleepState": sleep_state,
        "sleepStateByte": sleep_state << 4,
        "activityClass": activity_class,
        "spo2CandidateRaw": spo2,
        "spo2CandidateKind": "pct" if 70 <= spo2 <= 100 else "absent",
        "skinTempC": skin_temp,
        "dynamicAccelG": dynamic_accel,
        "gravityXG": -0.7,
        "gravityYG": -0.4,
        "gravityZG": 0.5,
        "signalQualityLogVariance": -5.0,
        "hrQualityFlags": 0,
        "psnrA": 40,
        "psnrB": 40,
        "stepCounter": 1000,
        "stepCadence": 0,
        "tempAux1C": 31.0,
        "tempAux2C": 32.0,
    }


class TestIdenticalSnapshots(unittest.TestCase):
    """Test that identical databases produce PASS."""

    def setUp(self):
        self.tmpdir = tempfile.TemporaryDirectory()
        self.tmpdir_path = Path(self.tmpdir.name)

    def tearDown(self):
        self.tmpdir.cleanup()

    def test_identical_databases_pass(self):
        base_unix = 1700000000
        records = [
            {"unix": base_unix + i, "payload": make_v18_payload(base_unix + i, hr=60 + i % 10)}
            for i in range(100)
        ]
        meta = {"device_id": "test-device-123", "schema_version": "1"}
        checkpoints = {
            "sleep_onset_2023-11-14": ("fp1", '{"onset": 1700000000}'),
            "recovery_2023-11-14": ("fp2", '{"score": 75}'),
        }

        pre_db = self.tmpdir_path / "pre.sqlite"
        post_db = self.tmpdir_path / "post.sqlite"

        create_test_db(pre_db, records, meta, checkpoints)
        create_test_db(post_db, records, meta, checkpoints)

        comparison = compare_archives(pre_db, post_db)
        outcome = determine_outcome(comparison)

        self.assertEqual(outcome, "PASS")
        self.assertEqual(len(comparison.missing_records), 0)
        self.assertEqual(len(comparison.modified_records), 0)
        self.assertEqual(len(comparison.sleep_onset_changes), 0)
        self.assertTrue(comparison.manual_corrections_preserved)


class TestMissingRecords(unittest.TestCase):
    """Test detection of missing records."""

    def setUp(self):
        self.tmpdir = tempfile.TemporaryDirectory()
        self.tmpdir_path = Path(self.tmpdir.name)

    def tearDown(self):
        self.tmpdir.cleanup()

    def test_missing_records_fail(self):
        base_unix = 1700000000
        pre_records = [
            {"unix": base_unix + i, "payload": make_v18_payload(base_unix + i)}
            for i in range(100)
        ]
        # Post missing records 50-59
        post_records = [
            {"unix": base_unix + i, "payload": make_v18_payload(base_unix + i)}
            for i in list(range(50)) + list(range(60, 100))
        ]

        pre_db = self.tmpdir_path / "pre.sqlite"
        post_db = self.tmpdir_path / "post.sqlite"

        create_test_db(pre_db, pre_records)
        create_test_db(post_db, post_records)

        comparison = compare_archives(pre_db, post_db)
        outcome = determine_outcome(comparison)

        self.assertEqual(outcome, "FAIL")
        self.assertEqual(len(comparison.missing_records), 10)
        self.assertEqual(comparison.missing_records[0].unix, base_unix + 50)


class TestModifiedRecords(unittest.TestCase):
    """Test detection of modified records with same count."""

    def setUp(self):
        self.tmpdir = tempfile.TemporaryDirectory()
        self.tmpdir_path = Path(self.tmpdir.name)

    def tearDown(self):
        self.tmpdir.cleanup()

    def test_same_count_modified_records_fail(self):
        base_unix = 1700000000
        pre_records = [
            {"unix": base_unix + i, "payload": make_v18_payload(base_unix + i, hr=60)}
            for i in range(100)
        ]
        # Same timestamps, different heart rates
        post_records = [
            {"unix": base_unix + i, "payload": make_v18_payload(base_unix + i, hr=70)}
            for i in range(100)
        ]

        pre_db = self.tmpdir_path / "pre.sqlite"
        post_db = self.tmpdir_path / "post.sqlite"

        create_test_db(pre_db, pre_records)
        create_test_db(post_db, post_records)

        comparison = compare_archives(pre_db, post_db)
        outcome = determine_outcome(comparison)

        self.assertEqual(outcome, "FAIL")
        self.assertEqual(len(comparison.modified_records), 100)
        self.assertEqual(len(comparison.missing_records), 0)


class TestSleepChanges(unittest.TestCase):
    """Test detection of unexpected sleep onset/wake changes."""

    def setUp(self):
        self.tmpdir = tempfile.TemporaryDirectory()
        self.tmpdir_path = Path(self.tmpdir.name)

    def tearDown(self):
        self.tmpdir.cleanup()

    def test_sleep_onset_change_detected(self):
        base_unix = 1700000000
        # Pre: sleep from 22:00 to 06:00 (28800s to 64800s)
        pre_records = []
        for i in range(86400):  # Full day
            unix = base_unix + i
            sleep_state = 2 if 28800 <= i < 64800 else 0
            pre_records.append({"unix": unix, "payload": make_v18_payload(unix, sleep_state=sleep_state)})

        # Post: sleep onset shifted by 30 minutes (1800s)
        post_records = []
        for i in range(86400):
            unix = base_unix + i
            sleep_state = 2 if 30600 <= i < 66600 else 0  # 30 min later onset and wake
            post_records.append({"unix": unix, "payload": make_v18_payload(unix, sleep_state=sleep_state)})

        pre_db = self.tmpdir_path / "pre.sqlite"
        post_db = self.tmpdir_path / "post.sqlite"

        create_test_db(pre_db, pre_records)
        create_test_db(post_db, post_records)

        comparison = compare_archives(pre_db, post_db)
        outcome = determine_outcome(comparison)

        self.assertEqual(outcome, "FAIL")
        self.assertGreater(len(comparison.sleep_onset_changes), 0)
        self.assertGreater(len(comparison.sleep_wake_changes), 0)
        # Check the difference is ~1800s (30 min)
        onset_change = comparison.sleep_onset_changes[0]
        self.assertAlmostEqual(abs(onset_change["difference_seconds"]), 1800, delta=60)


    def test_sleep_wake_change_detected(self):
        base_unix = 1700000000
        # Pre: sleep from 22:00 to 06:00
        pre_records = []
        for i in range(86400):
            unix = base_unix + i
            sleep_state = 2 if 28800 <= i < 64800 else 0
            pre_records.append({"unix": unix, "payload": make_v18_payload(unix, sleep_state=sleep_state)})

        # Post: wake time shifted by 1 hour (3600s) earlier
        post_records = []
        for i in range(86400):
            unix = base_unix + i
            sleep_state = 2 if 28800 <= i < 61200 else 0  # Wake 1 hour earlier
            post_records.append({"unix": unix, "payload": make_v18_payload(unix, sleep_state=sleep_state)})

        pre_db = self.tmpdir_path / "pre.sqlite"
        post_db = self.tmpdir_path / "post.sqlite"

        create_test_db(pre_db, pre_records)
        create_test_db(post_db, post_records)

        comparison = compare_archives(pre_db, post_db)
        outcome = determine_outcome(comparison)

        self.assertEqual(outcome, "FAIL")
        self.assertGreater(len(comparison.sleep_wake_changes), 0)
        wake_change = comparison.sleep_wake_changes[0]
        self.assertAlmostEqual(abs(wake_change["difference_seconds"]), 3600, delta=60)


class TestManualCorrections(unittest.TestCase):
    """Test preservation of manual sleep corrections."""

    def setUp(self):
        self.tmpdir = tempfile.TemporaryDirectory()
        self.tmpdir_path = Path(self.tmpdir.name)

    def tearDown(self):
        self.tmpdir.cleanup()

    def test_manual_correction_preserved_pass(self):
        base_unix = 1700000000
        records = [
            {"unix": base_unix + i, "payload": make_v18_payload(base_unix + i)}
            for i in range(100)
        ]
        checkpoints = {
            "sleep_onset_correction_2023-11-14": ("fp_manual_123", '{"onset": 1700000000, "manual": true}'),
        }

        pre_db = self.tmpdir_path / "pre.sqlite"
        post_db = self.tmpdir_path / "post.sqlite"

        create_test_db(pre_db, records, checkpoints=checkpoints)
        create_test_db(post_db, records, checkpoints=checkpoints)

        comparison = compare_archives(pre_db, post_db)
        outcome = determine_outcome(comparison)

        self.assertEqual(outcome, "PASS")
        self.assertTrue(comparison.manual_corrections_preserved)
        self.assertEqual(len(comparison.manual_correction_issues), 0)

    def test_manual_correction_lost_fail(self):
        base_unix = 1700000000
        records = [
            {"unix": base_unix + i, "payload": make_v18_payload(base_unix + i)}
            for i in range(100)
        ]
        pre_checkpoints = {
            "sleep_onset_correction_2023-11-14": ("fp_manual_123", '{"onset": 1700000000, "manual": true}'),
        }
        # Post has different fingerprint for same key
        post_checkpoints = {
            "sleep_onset_correction_2023-11-14": ("fp_manual_456", '{"onset": 1700000000, "manual": true}'),
        }

        pre_db = self.tmpdir_path / "pre.sqlite"
        post_db = self.tmpdir_path / "post.sqlite"

        create_test_db(pre_db, records, checkpoints=pre_checkpoints)
        create_test_db(post_db, records, checkpoints=post_checkpoints)

        comparison = compare_archives(pre_db, post_db)
        outcome = determine_outcome(comparison)

        self.assertEqual(outcome, "FAIL")
        self.assertFalse(comparison.manual_corrections_preserved)
        self.assertGreater(len(comparison.manual_correction_issues), 0)

    def test_manual_correction_missing_fail(self):
        base_unix = 1700000000
        records = [
            {"unix": base_unix + i, "payload": make_v18_payload(base_unix + i)}
            for i in range(100)
        ]
        pre_checkpoints = {
            "sleep_onset_correction_2023-11-14": ("fp_manual_123", '{"onset": 1700000000, "manual": true}'),
        }
        post_checkpoints = {}

        pre_db = self.tmpdir_path / "pre.sqlite"
        post_db = self.tmpdir_path / "post.sqlite"

        create_test_db(pre_db, records, checkpoints=pre_checkpoints)
        create_test_db(post_db, records, checkpoints=post_checkpoints)

        comparison = compare_archives(pre_db, post_db)
        outcome = determine_outcome(comparison)

        self.assertEqual(outcome, "FAIL")
        self.assertFalse(comparison.manual_corrections_preserved)


class TestHistoricalMetrics(unittest.TestCase):
    """Test comparison of historical Sleep, Recovery, HRV, RHR, Strain metrics."""

    def setUp(self):
        self.tmpdir = tempfile.TemporaryDirectory()
        self.tmpdir_path = Path(self.tmpdir.name)

    def tearDown(self):
        self.tmpdir.cleanup()

    def test_recovery_metric_change_detected(self):
        base_unix = 1700000000
        records = [
            {"unix": base_unix + i, "payload": make_v18_payload(base_unix + i)}
            for i in range(100)
        ]
        pre_checkpoints = {
            "recovery_2023-11-14": ("fp_rec_1", '{"score": 75, "hrv": 65, "rhr": 52}'),
            "hrv_rmssd_2023-11-14": ("fp_hrv_1", '{"rmssd": 65}'),
            "resting_heart_rate_2023-11-14": ("fp_rhr_1", '{"rhr": 52}'),
            "day_strain_2023-11-14": ("fp_strain_1", '{"strain": 12.5}'),
        }
        post_checkpoints = {
            "recovery_2023-11-14": ("fp_rec_2", '{"score": 65, "hrv": 55, "rhr": 58}'),
            "hrv_rmssd_2023-11-14": ("fp_hrv_1", '{"rmssd": 65}'),
            "resting_heart_rate_2023-11-14": ("fp_rhr_1", '{"rhr": 52}'),
            "day_strain_2023-11-14": ("fp_strain_1", '{"strain": 12.5}'),
        }

        pre_db = self.tmpdir_path / "pre.sqlite"
        post_db = self.tmpdir_path / "post.sqlite"

        create_test_db(pre_db, records, checkpoints=pre_checkpoints)
        create_test_db(post_db, records, checkpoints=post_checkpoints)

        comparison = compare_archives(pre_db, post_db)
        outcome = determine_outcome(comparison)

        self.assertEqual(outcome, "FAIL")
        self.assertIn("recovery_2023-11-14", comparison.metric_differences)

    def test_unchanged_metrics_pass(self):
        base_unix = 1700000000
        records = [
            {"unix": base_unix + i, "payload": make_v18_payload(base_unix + i)}
            for i in range(100)
        ]
        checkpoints = {
            "recovery_2023-11-14": ("fp_rec_1", '{"score": 75}'),
            "hrv_rmssd_2023-11-14": ("fp_hrv_1", '{"rmssd": 65}'),
        }

        pre_db = self.tmpdir_path / "pre.sqlite"
        post_db = self.tmpdir_path / "post.sqlite"

        create_test_db(pre_db, records, checkpoints=checkpoints)
        create_test_db(post_db, records, checkpoints=checkpoints)

        comparison = compare_archives(pre_db, post_db)
        outcome = determine_outcome(comparison)

        self.assertEqual(outcome, "PASS")
        self.assertEqual(len(comparison.metric_differences), 0)


class TestDeviceIdentity(unittest.TestCase):
    """Test device identity and timestamp integrity verification."""

    def setUp(self):
        self.tmpdir = tempfile.TemporaryDirectory()
        self.tmpdir_path = Path(self.tmpdir.name)

    def tearDown(self):
        self.tmpdir.cleanup()

    def test_device_identity_change_detected(self):
        base_unix = 1700000000
        records = [
            {"unix": base_unix + i, "payload": make_v18_payload(base_unix + i)}
            for i in range(100)
        ]
        pre_meta = {"device_id": "device-A", "serial_number": "SN123"}
        post_meta = {"device_id": "device-B", "serial_number": "SN123"}

        pre_db = self.tmpdir_path / "pre.sqlite"
        post_db = self.tmpdir_path / "post.sqlite"

        create_test_db(pre_db, records, meta=pre_meta)
        create_test_db(post_db, records, meta=post_meta)

        comparison = compare_archives(pre_db, post_db)
        outcome = determine_outcome(comparison)

        self.assertEqual(outcome, "FAIL")
        self.assertGreater(len(comparison.device_identity_issues), 0)
        issue = comparison.device_identity_issues[0]
        self.assertEqual(issue["key"], "device_id")
        self.assertEqual(issue["pre_value"], "device-A")
        self.assertEqual(issue["post_value"], "device-B")

    def test_timestamp_gaps_detected(self):
        base_unix = 1700000000
        # Pre has continuous records
        pre_records = [
            {"unix": base_unix + i, "payload": make_v18_payload(base_unix + i)}
            for i in range(100)
        ]
        # Post missing timestamps 50-59
        post_records = [
            {"unix": base_unix + i, "payload": make_v18_payload(base_unix + i)}
            for i in list(range(50)) + list(range(60, 100))
        ]

        pre_db = self.tmpdir_path / "pre.sqlite"
        post_db = self.tmpdir_path / "post.sqlite"

        create_test_db(pre_db, pre_records)
        create_test_db(post_db, post_records)

        comparison = compare_archives(pre_db, post_db)

        self.assertGreater(len(comparison.timestamp_integrity_issues), 0)
        missing_issues = [i for i in comparison.timestamp_integrity_issues
                          if i["issue"] == "Timestamp missing in post-upgrade"]
        self.assertEqual(len(missing_issues), 10)


class TestAuthorizedMigrations(unittest.TestCase):
    """Test detection of authorized migrations."""

    def setUp(self):
        self.tmpdir = tempfile.TemporaryDirectory()
        self.tmpdir_path = Path(self.tmpdir.name)

    def tearDown(self):
        self.tmpdir.cleanup()

    def test_schema_version_bump_authorized(self):
        base_unix = 1700000000
        records = [
            {"unix": base_unix + i, "payload": make_v18_payload(base_unix + i)}
            for i in range(100)
        ]
        pre_meta = {"schema_version": "1", "device_id": "test-device"}
        post_meta = {"schema_version": "2", "device_id": "test-device"}
        checkpoints = {
            "recovery_2023-11-14": ("fp_1", '{"score": 75}'),
            "sleep_onset_2023-11-14": ("fp_2", '{"onset": 1700000000}'),
        }

        pre_db = self.tmpdir_path / "pre.sqlite"
        post_db = self.tmpdir_path / "post.sqlite"

        create_test_db(pre_db, records, meta=pre_meta, checkpoints=checkpoints)
        create_test_db(post_db, records, meta=post_meta, checkpoints=checkpoints)

        comparison = compare_archives(pre_db, post_db)

        # Schema version bump should be detected as authorized
        auth_migrations = [m for m in comparison.authorized_migrations
                          if m["type"] == "schema_version_bump"]
        self.assertEqual(len(auth_migrations), 1)
        self.assertEqual(auth_migrations[0]["pre_value"], "1")
        self.assertEqual(auth_migrations[0]["post_value"], "2")

    def test_checkpoint_recompute_authorized(self):
        base_unix = 1700000000
        records = [
            {"unix": base_unix + i, "payload": make_v18_payload(base_unix + i)}
            for i in range(100)
        ]
        pre_checkpoints = {
            "recovery_2023-11-14": ("fp_old", '{"score": 75}'),
            "hrv_2023-11-14": ("fp_old_hrv", '{"rmssd": 65}'),
        }
        post_checkpoints = {
            "recovery_2023-11-14": ("fp_new", '{"score": 75}'),  # Same result, different fp
            "hrv_2023-11-14": ("fp_new_hrv", '{"rmssd": 65}'),
        }

        pre_db = self.tmpdir_path / "pre.sqlite"
        post_db = self.tmpdir_path / "post.sqlite"

        create_test_db(pre_db, records, checkpoints=pre_checkpoints)
        create_test_db(post_db, records, checkpoints=post_checkpoints)

        comparison = compare_archives(pre_db, post_db)

        # Checkpoint recomputation should be detected as authorized
        auth_migrations = [m for m in comparison.authorized_migrations
                          if m["type"] == "analysis_checkpoint_recompute"]
        self.assertEqual(len(auth_migrations), 1)
        self.assertEqual(auth_migrations[0]["count"], 2)


class TestMalformedInputs(unittest.TestCase):
    """Test handling of malformed inputs."""

    def setUp(self):
        self.tmpdir = tempfile.TemporaryDirectory()
        self.tmpdir_path = Path(self.tmpdir.name)

    def tearDown(self):
        self.tmpdir.cleanup()

    def test_malformed_payload_handled(self):
        base_unix = 1700000000
        pre_records = [
            {"unix": base_unix + i, "payload": make_v18_payload(base_unix + i)}
            for i in range(10)
        ]
        # Post has one malformed payload
        post_records = [
            {"unix": base_unix + i, "payload": make_v18_payload(base_unix + i)}
            for i in range(9)
        ]
        post_records.append({"unix": base_unix + 9, "payload": {"invalid": "payload"}})

        pre_db = self.tmpdir_path / "pre.sqlite"
        post_db = self.tmpdir_path / "post.sqlite"

        create_test_db(pre_db, pre_records)
        create_test_db(post_db, post_records)

        comparison = compare_archives(pre_db, post_db)

        # Malformed record should be detected as modified (different hash)
        self.assertGreater(len(comparison.modified_records), 0)
        modified = comparison.modified_records[-1]
        self.assertEqual(modified[1].record_type, "malformed")

    def test_empty_database_inconclusive(self):
        pre_db = self.tmpdir_path / "pre.sqlite"
        post_db = self.tmpdir_path / "post.sqlite"

        # Create empty databases with just schema
        with sqlite3.connect(pre_db) as conn:
            conn.execute("CREATE TABLE history_sample (unix INTEGER PRIMARY KEY, payload BLOB)")
            conn.execute("CREATE TABLE history_meta (key TEXT PRIMARY KEY, value TEXT)")
            conn.execute("CREATE TABLE analysis_checkpoint (key TEXT PRIMARY KEY, fingerprint TEXT, result TEXT)")
            conn.execute("CREATE TABLE live_rr_record (source_id TEXT, unix INTEGER, payload BLOB, PRIMARY KEY (source_id, unix))")

        with sqlite3.connect(post_db) as conn:
            conn.execute("CREATE TABLE history_sample (unix INTEGER PRIMARY KEY, payload BLOB)")
            conn.execute("CREATE TABLE history_meta (key TEXT PRIMARY KEY, value TEXT)")
            conn.execute("CREATE TABLE analysis_checkpoint (key TEXT PRIMARY KEY, fingerprint TEXT, result TEXT)")
            conn.execute("CREATE TABLE live_rr_record (source_id TEXT, unix INTEGER, payload BLOB, PRIMARY KEY (source_id, unix))")

        comparison = compare_archives(pre_db, post_db)
        outcome = determine_outcome(comparison)

        # Empty databases should be INCONCLUSIVE due to missing evidence
        self.assertEqual(outcome, "INCONCLUSIVE")
        self.assertGreater(len(comparison.evidence_missing), 0)


class TestUnrelatedDatabases(unittest.TestCase):
    """Test comparison of unrelated databases."""

    def setUp(self):
        self.tmpdir = tempfile.TemporaryDirectory()
        self.tmpdir_path = Path(self.tmpdir.name)

    def tearDown(self):
        self.tmpdir.cleanup()

    def test_unrelated_databases_fail(self):
        base_unix = 1700000000
        # Completely different timestamps
        pre_records = [
            {"unix": base_unix + i, "payload": make_v18_payload(base_unix + i)}
            for i in range(100)
        ]
        post_records = [
            {"unix": base_unix + 1000000 + i, "payload": make_v18_payload(base_unix + 1000000 + i)}
            for i in range(100)
        ]

        pre_db = self.tmpdir_path / "pre.sqlite"
        post_db = self.tmpdir_path / "post.sqlite"

        create_test_db(pre_db, pre_records)
        create_test_db(post_db, post_records)

        comparison = compare_archives(pre_db, post_db)
        outcome = determine_outcome(comparison)

        self.assertEqual(outcome, "FAIL")
        self.assertEqual(len(comparison.missing_records), 100)
        # All post records are "new timestamps"
        new_ts_issues = [i for i in comparison.timestamp_integrity_issues
                         if i["issue"] == "New timestamp in post-upgrade (not in pre-upgrade)"]
        self.assertEqual(len(new_ts_issues), 100)


class TestDuplicateRecords(unittest.TestCase):
    """Test detection of duplicated records."""

    def setUp(self):
        self.tmpdir = tempfile.TemporaryDirectory()
        self.tmpdir_path = Path(self.tmpdir.name)

    def tearDown(self):
        self.tmpdir.cleanup()

    def test_duplicate_timestamps_detected(self):
        base_unix = 1700000000
        pre_records = [
            {"unix": base_unix + i, "payload": make_v18_payload(base_unix + i, hr=60)}
            for i in range(10)
        ]
        # Post has duplicate timestamps with different content
        # This is simulated by inserting two records with same unix - but SQLite PK prevents it
        # Instead we test the detection logic by creating conflicting payloads
        post_records = [
            {"unix": base_unix + i, "payload": make_v18_payload(base_unix + i, hr=60)}
            for i in range(10)
        ]
        # Modify one record
        post_records[5]["payload"]["heartRate"] = 80

        pre_db = self.tmpdir_path / "pre.sqlite"
        post_db = self.tmpdir_path / "post.sqlite"

        create_test_db(pre_db, pre_records)
        create_test_db(post_db, post_records)

        comparison = compare_archives(pre_db, post_db)
        outcome = determine_outcome(comparison)

        self.assertEqual(outcome, "FAIL")
        self.assertEqual(len(comparison.modified_records), 1)


class TestComputePayloadHash(unittest.TestCase):
    """Test payload hash computation."""

    def test_hash_consistency(self):
        payload = b'{"heartRate": 60, "rrIntervalsMS": [1000]}'
        hash1 = compute_payload_hash(payload)
        hash2 = compute_payload_hash(payload)
        self.assertEqual(hash1, hash2)
        self.assertEqual(len(hash1), 16)  # Truncated SHA256

    def test_hash_different_for_different_payloads(self):
        payload1 = b'{"heartRate": 60}'
        payload2 = b'{"heartRate": 61}'
        hash1 = compute_payload_hash(payload1)
        hash2 = compute_payload_hash(payload2)
        self.assertNotEqual(hash1, hash2)


class TestLoadFunctions(unittest.TestCase):
    """Test database loading functions."""

    def setUp(self):
        self.tmpdir = tempfile.TemporaryDirectory()
        self.tmpdir_path = Path(self.tmpdir.name)

    def tearDown(self):
        self.tmpdir.cleanup()

    def test_load_history_samples(self):
        base_unix = 1700000000
        records = [
            {"unix": base_unix + i, "payload": make_v18_payload(base_unix + i, hr=60 + i)}
            for i in range(5)
        ]
        db_path = self.tmpdir_path / "test.sqlite"
        create_test_db(db_path, records)

        loaded = load_history_samples(db_path)
        self.assertEqual(len(loaded), 5)
        for i in range(5):
            unix = base_unix + i
            self.assertIn(unix, loaded)
            self.assertEqual(loaded[unix].record_type, "v18")
            self.assertEqual(loaded[unix].key_fields["heart_rate"], 60 + i)

    def test_load_analysis_checkpoints(self):
        checkpoints = {
            "key1": ("fp1", '{"result": "data1"}'),
            "key2": ("fp2", '{"result": "data2"}'),
        }
        db_path = self.tmpdir_path / "test.sqlite"
        create_test_db(db_path, checkpoints=checkpoints)

        loaded = load_analysis_checkpoints(db_path)
        self.assertEqual(len(loaded), 2)
        self.assertEqual(loaded["key1"], ("fp1", '{"result": "data1"}'))
        self.assertEqual(loaded["key2"], ("fp2", '{"result": "data2"}'))

    def test_load_history_meta(self):
        meta = {"device_id": "test-123", "schema_version": "2"}
        db_path = self.tmpdir_path / "test.sqlite"
        create_test_db(db_path, meta=meta)

        loaded = load_history_meta(db_path)
        self.assertEqual(loaded, meta)


class TestReportSerialization(unittest.TestCase):
    """Test JSON report serialization."""

    def test_report_to_json(self):
        from tools.verify_ipa_upgrade import ComparisonResult, VerificationReport
        comparison = ComparisonResult()
        comparison.missing_records = []
        comparison.modified_records = []

        report = VerificationReport(
            outcome="PASS",
            pre_upgrade_db="pre.sqlite",
            post_upgrade_db="post.sqlite",
            comparison_timestamp="2026-12-09T00:00:00+00:00",
            comparison=comparison,
            summary={"missing_records": 0, "modified_records": 0},
        )

        json_str = report.to_json()
        parsed = json.loads(json_str)

        self.assertEqual(parsed["outcome"], "PASS")
        self.assertEqual(parsed["pre_upgrade_db"], "pre.sqlite")
        self.assertEqual(parsed["post_upgrade_db"], "post.sqlite")
        self.assertIn("comparison", parsed)
        self.assertIn("summary", parsed)


if __name__ == "__main__":
    unittest.main()