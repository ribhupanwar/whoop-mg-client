"""Deterministic tests for the IPA Upgrade Integrity Guardian V1.

Builds synthetic STRAP snapshots (read-only) and verifies the detector's
behaviour across the seven acceptance scenarios:

1. Identical snapshots -> PASS
2. Historical record loss -> FAIL
3. Same row count with modified records -> FAIL
4. Unexpected sleep onset shift -> FAIL
5. Preserved manual corrections -> PASS
6. Explicitly authorized migration -> PASS
7. Invalid or unrelated snapshots -> FAIL / INCONCLUSIVE
"""

from __future__ import annotations

import json
import sqlite3
import sys
import tempfile
import unittest
from pathlib import Path

TOOLS_DIR = Path(__file__).resolve().parents[1] / "tools"
sys.path.insert(0, str(TOOLS_DIR))

from ipa_upgrade_integrity_guardian import (  # noqa: E402
    verify,
    EXIT_PASS,
    EXIT_FAIL,
    EXIT_INCONCLUSIVE,
)

BASE_UNIX = 1_700_000_000


def _payload(heart_rate: int, unix: int) -> bytes:
    record = {
        "header": {"version": 18, "flags": 0x80, "recordIndex": 1, "unix": unix, "subsecQ15": 0},
        "heartRate": heart_rate,
        "rrIntervalsMS": [],
        "sleepStateByte": 2,
        "sleepState": 2,
    }
    return json.dumps(record, sort_keys=True).encode("utf-8")


def make_snapshot(
    root: Path,
    name: str,
    records: list[tuple[int, dict]],
    sleep_sessions: list[dict] | None = None,
    manifest: dict | None = None,
) -> Path:
    """Build a read-only STRAP snapshot directory."""
    snap = root / name
    snap.mkdir(parents=True, exist_ok=True)

    db = snap / "history.sqlite"
    conn = sqlite3.connect(str(db))
    try:
        conn.execute("CREATE TABLE history_sample (unix INTEGER PRIMARY KEY, payload BLOB NOT NULL)")
        for unix, payload in records:
            conn.execute("INSERT INTO history_sample (unix, payload) VALUES (?, ?)", (unix, json.dumps(payload, sort_keys=True).encode("utf-8")))
        conn.commit()
    finally:
        conn.close()

    if sleep_sessions:
        vault = snap / "sleep-recovery"
        vault.mkdir(parents=True, exist_ok=True)
        for idx, session in enumerate(sleep_sessions):
            (vault / f"session-{idx}.json").write_text(json.dumps(session, sort_keys=True), encoding="utf-8")

    if manifest is not None:
        (snap / "manifest.json").write_text(json.dumps(manifest, sort_keys=True), encoding="utf-8")

    return snap


def sleep_session(source_start: int, start: int, end: int, version: int = 14, edited: bool = False,
                  tz: str | None = "America/New_York") -> dict:
    return {
        "sourceStartUnix": source_start,
        "startUnix": start,
        "endUnix": end,
        "version": version,
        "isEdited": edited,
        "timezoneIdentifier": tz,
        "lifecycleID": f"{source_start}-{end}",
    }


class TestIPAUpgradeIntegrityGuardian(unittest.TestCase):
    def setUp(self):
        self.tmp = Path(tempfile.mkdtemp(prefix="ipa-guardian-"))

    def _exit(self, a: Path, b: Path):
        return verify(str(a), str(b)).exit_code

    def test_identical_snapshots_pass(self):
        records = [(BASE_UNIX + i, {"heartRate": 60 + i}) for i in range(5)]
        sessions = [sleep_session(BASE_UNIX, BASE_UNIX, BASE_UNIX + 28800)]
        manifest = {"algorithmVersion": 14, "deviceId": "dev-1", "build": "b1"}
        a = make_snapshot(self.tmp, "pre", records, sessions, manifest)
        b = make_snapshot(self.tmp, "post", records, sessions, dict(manifest))
        code = self._exit(a, b)
        self.assertEqual(code, EXIT_PASS)

    def test_historical_record_loss_fail(self):
        pre_records = [(BASE_UNIX + i, {"heartRate": 60 + i}) for i in range(5)]
        post_records = pre_records[:3]  # lost 2 records
        manifest = {"algorithmVersion": 14, "deviceId": "dev-1", "build": "b1"}
        a = make_snapshot(self.tmp, "pre", pre_records, [], manifest)
        b = make_snapshot(self.tmp, "post", post_records, [], dict(manifest))
        code = self._exit(a, b)
        self.assertEqual(code, EXIT_FAIL)
        report = verify(str(a), str(b))
        self.assertEqual(len(report.historical.missing), 2)

    def test_same_row_count_modified_records_fail(self):
        pre_records = [(BASE_UNIX + i, {"heartRate": 60 + i}) for i in range(5)]
        post_records = [(BASE_UNIX + i, {"heartRate": 90 + i}) for i in range(5)]  # same count, modified content
        manifest = {"algorithmVersion": 14, "deviceId": "dev-1", "build": "b1"}
        a = make_snapshot(self.tmp, "pre", pre_records, [], manifest)
        b = make_snapshot(self.tmp, "post", post_records, [], dict(manifest))
        code = self._exit(a, b)
        self.assertEqual(code, EXIT_FAIL)
        report = verify(str(a), str(b))
        self.assertEqual(len(report.historical.modified), 5)
        self.assertEqual(report.historical.missing, [])
        self.assertEqual(report.historical.added, [])

    def test_unexpected_sleep_onset_shift_fail(self):
        records = [(BASE_UNIX + i, {"heartRate": 60}) for i in range(3)]
        pre_sessions = [sleep_session(BASE_UNIX, BASE_UNIX, BASE_UNIX + 28800)]
        post_sessions = [sleep_session(BASE_UNIX, BASE_UNIX + 900, BASE_UNIX + 28800)]  # onset shifted +900s
        manifest = {"algorithmVersion": 14, "deviceId": "dev-1", "build": "b1"}
        a = make_snapshot(self.tmp, "pre", records, pre_sessions, manifest)
        b = make_snapshot(self.tmp, "post", records, post_sessions, dict(manifest))
        code = self._exit(a, b)
        self.assertEqual(code, EXIT_FAIL)
        report = verify(str(a), str(b))
        changed = [d for _, _, d in report.sleep.matched if d]
        self.assertGreaterEqual(len(changed), 1)
        self.assertTrue(any("onset shift" in reason for d in changed for reason, _ in d))

    def test_preserved_manual_corrections_pass(self):
        records = [(BASE_UNIX + i, {"heartRate": 60}) for i in range(3)]
        # Manual correction (isEdited=True) preserved identically in both.
        session = sleep_session(BASE_UNIX, BASE_UNIX + 3600, BASE_UNIX + 32400, version=14, edited=True)
        manifest = {"algorithmVersion": 14, "deviceId": "dev-1", "build": "b1"}
        a = make_snapshot(self.tmp, "pre", records, [session], manifest)
        b = make_snapshot(self.tmp, "post", records, [dict(session)], dict(manifest))
        code = self._exit(a, b)
        self.assertEqual(code, EXIT_PASS)
        report = verify(str(a), str(b))
        self.assertEqual(len(report.sleep.matched), 1)
        self.assertEqual(report.sleep.matched[0][2], [])

    def test_explicitly_authorized_migration_pass(self):
        records = [(BASE_UNIX + i, {"heartRate": 60}) for i in range(3)]
        pre_sessions = [sleep_session(BASE_UNIX, BASE_UNIX, BASE_UNIX + 28800, version=14)]
        post_sessions = [sleep_session(BASE_UNIX, BASE_UNIX, BASE_UNIX + 28800, version=15)]
        pre_manifest = {"algorithmVersion": 14, "deviceId": "dev-1", "build": "b1", "authorizedMigration": True}
        post_manifest = {"algorithmVersion": 15, "deviceId": "dev-1", "build": "b2", "authorizedMigration": True}
        a = make_snapshot(self.tmp, "pre", records, pre_sessions, pre_manifest)
        b = make_snapshot(self.tmp, "post", records, post_sessions, post_manifest)
        code = self._exit(a, b)
        self.assertEqual(code, EXIT_PASS)
        report = verify(str(a), str(b))
        self.assertTrue(report.migration["authorized_migration"])
        self.assertTrue(report.migration["version_bump"])

    def test_unrelated_snapshots_rejected(self):
        records = [(BASE_UNIX + i, {"heartRate": 60}) for i in range(3)]
        pre_manifest = {"algorithmVersion": 14, "deviceId": "dev-a", "build": "b1"}
        post_manifest = {"algorithmVersion": 14, "deviceId": "dev-b", "build": "b2"}
        a = make_snapshot(self.tmp, "pre", records, [], pre_manifest)
        b = make_snapshot(self.tmp, "post", records, [], post_manifest)
        code = self._exit(a, b)
        self.assertEqual(code, EXIT_FAIL)

    def test_incomplete_snapshot_inconclusive(self):
        records = [(BASE_UNIX + i, {"heartRate": 60}) for i in range(3)]
        manifest = {"algorithmVersion": 14, "deviceId": "dev-1", "build": "b1"}
        a = make_snapshot(self.tmp, "pre", records, [], manifest)
        # post snapshot with no history database at all
        b = self.tmp / "post"
        b.mkdir(parents=True, exist_ok=True)
        (b / "manifest.json").write_text(json.dumps(manifest), encoding="utf-8")
        code = self._exit(a, b)
        self.assertEqual(code, EXIT_INCONCLUSIVE)


if __name__ == "__main__":
    unittest.main()
