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
import hashlib
import plistlib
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
        conn.execute("CREATE TABLE live_rr_record (source_id TEXT PRIMARY KEY, unix INTEGER NOT NULL, payload BLOB NOT NULL)")
        conn.execute("CREATE TABLE revision_evidence (source TEXT, revision INTEGER, epoch INTEGER, subsec INTEGER, sequence INTEGER, payload BLOB, PRIMARY KEY(source, revision, epoch, subsec, sequence, payload))")
        conn.execute("CREATE TABLE history_sync_checkpoint (id INTEGER PRIMARY KEY, device_identifier TEXT)")
        if manifest and manifest.get("deviceId"):
            conn.execute("INSERT INTO history_sync_checkpoint VALUES (1, ?)", (manifest["deviceId"],))
        for unix, payload in records:
            native = json.loads(_payload(payload.get("heartRate", 60), unix))
            native.update(payload)
            conn.execute("INSERT INTO history_sample VALUES (?, ?)", (unix, json.dumps(native, sort_keys=True).encode()))
        conn.commit()
    finally:
        conn.close()

    sessions = sleep_sessions or []
    days = [{"dateKey": "2023-11-15", "state": "sleep", "lnRMSSD": 3.2,
             "restingHR": 50, "strain": 0, "sleepHours": 8, "sleepPerformancePct": 90}]
    prefs = {
        "strap.capture.summary.v1": json.dumps({"sleepSessions": sessions}).encode(),
        "strap.days.v1": json.dumps(days).encode(),
        "strap.sleep.analysis.v1": json.dumps({"performancePct": 90}).encode(),
        "strap.sleep.time.corrections.v1": {
            str(s["sourceStartUnix"]): [s["startUnix"], s["endUnix"]]
            for s in sessions if s["isEdited"]
        },
    }
    (snap / "persisted-records.plist").write_bytes(plistlib.dumps(prefs))
    native_manifest = dict(manifest or {})
    native_manifest.update(formatVersion=1, purpose="diagnostics",
                           database={"rows": len(records)})
    _refresh_manifest(snap, native_manifest)
    return snap


def _refresh_manifest(snap, manifest=None):
    if manifest is None:
        manifest = json.loads((snap / "manifest.json").read_text())
    manifest["files"] = []
    for path in sorted(snap.rglob("*")):
        if path.is_file() and path.name != "manifest.json":
            data = path.read_bytes()
            manifest["files"].append({"path": path.relative_to(snap).as_posix(),
                                      "bytes": len(data), "sha256": hashlib.sha256(data).hexdigest()})
    (snap / "manifest.json").write_text(json.dumps(manifest))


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
        self.assertEqual(self._exit(a, b), EXIT_FAIL)
        report = verify(str(a), str(b), authorized_migration=(14, 15))
        self.assertEqual(report.exit_code, EXIT_PASS)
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

    def _pair(self, edited=False):
        rows = [(BASE_UNIX + i, {"heartRate": 60, "dynamicAccelG": 0.0000001}) for i in range(3)]
        sessions = [sleep_session(BASE_UNIX, BASE_UNIX, BASE_UNIX + 28800, edited=edited)]
        manifest = {"algorithmVersion": 14, "deviceId": "band-a", "build": "b1"}
        return (make_snapshot(self.tmp, "a", rows, sessions, manifest),
                make_snapshot(self.tmp, "b", rows, sessions, manifest))

    def _prefs(self, snap, mutate):
        path = snap / "persisted-records.plist"
        data = plistlib.loads(path.read_bytes())
        mutate(data)
        path.write_bytes(plistlib.dumps(data))
        _refresh_manifest(snap)

    def _db(self, snap, sql, args=()):
        conn = sqlite3.connect(snap / "history.sqlite")
        try:
            conn.execute(sql, args)
            conn.commit()
        finally:
            conn.close()
        _refresh_manifest(snap)

    def test_missing_preferences_inconclusive(self):
        a, b = self._pair()
        (b / "persisted-records.plist").unlink()
        _refresh_manifest(b)
        self.assertEqual(self._exit(a, b), EXIT_INCONCLUSIVE)

    def test_bundle_identifier_is_not_band_identity(self):
        a, b = self._pair()
        for snap in (a, b):
            self._db(snap, "DELETE FROM history_sync_checkpoint")
            m = json.loads((snap / "manifest.json").read_text())
            m.pop("deviceId")
            m["bundleIdentifier"] = "com.strap"
            _refresh_manifest(snap, m)
        self.assertEqual(self._exit(a, b), EXIT_INCONCLUSIVE)

    def test_device_checkpoint_mismatch(self):
        a, b = self._pair()
        self._db(b, "UPDATE history_sync_checkpoint SET device_identifier='band-b'")
        self.assertEqual(self._exit(a, b), EXIT_FAIL)

    def test_duplicate_days(self):
        a, b = self._pair()
        def duplicate(p):
            days = json.loads(p["strap.days.v1"])
            p["strap.days.v1"] = json.dumps(days + days).encode()
        self._prefs(b, duplicate)
        self.assertEqual(self._exit(a, b), EXIT_FAIL)

    def test_zero_and_null_are_distinct(self):
        a, b = self._pair()
        def change(p):
            days = json.loads(p["strap.days.v1"])
            days[0]["strain"] = None
            p["strap.days.v1"] = json.dumps(days).encode()
        self._prefs(b, change)
        self.assertEqual(self._exit(a, b), EXIT_FAIL)

    def test_metric_source_change(self):
        a, b = self._pair()
        def change(p):
            days = json.loads(p["strap.days.v1"])
            days[0]["source"] = "other-device"
            p["strap.days.v1"] = json.dumps(days).encode()
        self._prefs(b, change)
        self.assertEqual(self._exit(a, b), EXIT_FAIL)

    def test_lost_correction(self):
        a, b = self._pair(edited=True)
        self._prefs(b, lambda p: p["strap.sleep.time.corrections.v1"].clear())
        self.assertEqual(self._exit(a, b), EXIT_FAIL)

    def test_duplicate_sleep(self):
        a, b = self._pair()
        def duplicate(p):
            summary = json.loads(p["strap.capture.summary.v1"])
            summary["sleepSessions"] *= 2
            p["strap.capture.summary.v1"] = json.dumps(summary).encode()
        self._prefs(b, duplicate)
        self.assertEqual(self._exit(a, b), EXIT_FAIL)

    def test_missing_sleep_evidence(self):
        a, b = self._pair()
        self._prefs(b, lambda p: p.pop("strap.capture.summary.v1"))
        self.assertEqual(self._exit(a, b), EXIT_FAIL)

    def test_submicrosecond_change(self):
        a, b = self._pair()
        payload = json.loads(_payload(60, BASE_UNIX))
        payload["dynamicAccelG"] = 0.0000002
        self._db(b, "UPDATE history_sample SET payload=? WHERE unix=?", (json.dumps(payload).encode(), BASE_UNIX))
        self.assertEqual(self._exit(a, b), EXIT_FAIL)

    def test_timestamp_mismatch(self):
        a, b = self._pair()
        self._db(b, "UPDATE history_sample SET unix=? WHERE unix=?", (BASE_UNIX + 10, BASE_UNIX))
        self.assertEqual(self._exit(a, b), EXIT_FAIL)

    def test_corrupt_sample_never_passes(self):
        a, b = self._pair()
        self._db(b, "UPDATE history_sample SET payload=? WHERE unix=?", (b"not-json", BASE_UNIX))
        self.assertNotEqual(self._exit(a, b), EXIT_PASS)

    def test_checksum_tampering(self):
        a, b = self._pair()
        (b / "persisted-records.plist").write_bytes(b"tampered")
        self.assertEqual(self._exit(a, b), EXIT_FAIL)

    def test_unapproved_version_bump(self):
        a, b = self._pair()
        m = json.loads((b / "manifest.json").read_text())
        m["algorithmVersion"] = 15
        m["authorizedMigration"] = True
        _refresh_manifest(b, m)
        self.assertEqual(self._exit(a, b), EXIT_FAIL)

    def test_live_rr_loss(self):
        a, b = self._pair()
        rr = {"id": "rr1", "source": "WHOOP Type-40", "sample": {"unix": BASE_UNIX}}
        self._db(a, "INSERT INTO live_rr_record VALUES (?, ?, ?)", ("rr1", BASE_UNIX, json.dumps(rr).encode()))
        self.assertEqual(self._exit(a, b), EXIT_FAIL)


class TestDailyReliabilityRegressionScenarios(unittest.TestCase):
    """Daily regression scenarios layered on Guardian V1.1 (PR #536).

    These reuse ``verify`` and the synthetic snapshot builder. They do not
    re-implement Guardian checks and do not weaken existing assertions.
    """

    def setUp(self):
        self.tmp = Path(tempfile.mkdtemp(prefix="strap-daily-reliability-"))
        self.records = [(BASE_UNIX + i, {"heartRate": 60 + i}) for i in range(30)]
        self.manifest = {"algorithmVersion": 15, "deviceId": "band-daily", "build": "ipa-41"}
        self.default_days = [{"dateKey": "2023-11-15", "state": "sleep", "lnRMSSD": 3.2,
                              "restingHR": 50, "strain": 4.2, "sleepHours": 8,
                              "sleepPerformancePct": 90}]

    def _snapshot(self, name, sessions, *, days=None, manifest=None, records=None):
        return make_snapshot(self.tmp, name, self.records if records is None else records,
                             sessions, dict(manifest or self.manifest))

    def _set_days(self, snap, days):
        path = snap / "persisted-records.plist"
        prefs = plistlib.loads(path.read_bytes())
        prefs["strap.days.v1"] = json.dumps(days).encode()
        path.write_bytes(plistlib.dumps(prefs))
        _refresh_manifest(snap)

    # 1. Historical boundaries survive an upgrade.

    def test_historical_sleep_boundaries_survive_an_upgrade(self):
        pre_session = sleep_session(BASE_UNIX, BASE_UNIX, BASE_UNIX + 28800, version=14)
        edited = sleep_session(BASE_UNIX + 90000, BASE_UNIX + 94320,
                               BASE_UNIX + 120000, version=14, edited=True)
        pre_manifest = dict(self.manifest, algorithmVersion=14, build="ipa-40")

        post_session = sleep_session(BASE_UNIX, BASE_UNIX, BASE_UNIX + 28800, version=15)
        post_edited = sleep_session(BASE_UNIX + 90000, BASE_UNIX + 94320,
                                    BASE_UNIX + 120000, version=15, edited=True)

        a = self._snapshot("pre", [pre_session, edited], manifest=pre_manifest)
        b = self._snapshot("post", [post_session, post_edited])

        report = verify(str(a), str(b), authorized_migration=(14, 15))
        self.assertEqual(report.exit_code, EXIT_PASS)
        self.assertEqual(len(report.sleep.matched), 2)
        for before, after, reasons in report.sleep.matched:
            self.assertEqual(before.start_unix, after.start_unix)
            self.assertEqual(before.end_unix, after.end_unix)
            self.assertTrue(all(is_version for _, is_version in reasons))
        self.assertFalse(report.sleep.boundary_or_correction_change)

    # 2. Manual corrections survive the upgrade.

    def test_manual_corrections_survive_an_upgrade(self):
        edited = sleep_session(BASE_UNIX, BASE_UNIX + 1800, BASE_UNIX + 27000,
                               version=14, edited=True)
        pre_manifest = dict(self.manifest, algorithmVersion=14, build="ipa-40")
        a = self._snapshot("pre", [edited], manifest=pre_manifest)
        b = self._snapshot("post", [dict(edited, version=15)])

        report = verify(str(a), str(b), authorized_migration=(14, 15))
        self.assertEqual(report.exit_code, EXIT_PASS)
        self.assertEqual(report.sleep.sessions_a[0].is_edited, True)
        self.assertEqual(report.sleep.sessions_b[0].is_edited, True)
        self.assertEqual(report.sleep.sessions_a[0].content_hash,
                         report.sleep.sessions_b[0].content_hash)
        correction_check = next(c for c in report.checks if c.name == "manual_corrections")
        self.assertEqual(correction_check.status, "PASS")

    # 3. Persisted daily metrics are preserved unless recalculated.

    def test_persisted_daily_metrics_are_preserved_across_the_upgrade(self):
        session = sleep_session(BASE_UNIX, BASE_UNIX, BASE_UNIX + 28800, version=14)
        pre_manifest = dict(self.manifest, algorithmVersion=14, build="ipa-40")
        a = self._snapshot("pre", [session], manifest=pre_manifest)
        b = self._snapshot("post", [dict(session, version=15)])

        report = verify(str(a), str(b), authorized_migration=(14, 15))
        self.assertEqual(report.exit_code, EXIT_PASS)
        self.assertFalse(any(m.has_unintended_change for m in report.metrics))

        # An unvalidated metric rewrite is still a failure, even during a
        # version transition.
        changed = [dict(self.default_days[0], sleepPerformancePct=64)]
        self._set_days(b, changed)
        changed_report = verify(str(a), str(b), authorized_migration=(14, 15))
        self.assertEqual(changed_report.exit_code, EXIT_FAIL)
        metric_check = next(c for c in changed_report.checks if c.name == "metrics")
        self.assertEqual(metric_check.status, "FAIL")

    # 4. A new algorithm version must not expand a confirmed night.

    def test_new_algorithm_version_does_not_expand_a_confirmed_session(self):
        pre_session = sleep_session(BASE_UNIX, BASE_UNIX, BASE_UNIX + 28800, version=14)
        expanded = sleep_session(BASE_UNIX, BASE_UNIX, BASE_UNIX + 30600, version=15)
        pre_manifest = dict(self.manifest, algorithmVersion=14, build="ipa-40")

        a = self._snapshot("pre", [pre_session], manifest=pre_manifest)
        b = self._snapshot("post", [expanded])

        report = verify(str(a), str(b), authorized_migration=(14, 15))
        self.assertEqual(report.exit_code, EXIT_FAIL)
        # The confirmed wake cannot be replaced by an expanded identity, even
        # with an authorized version bump.
        self.assertEqual(len(report.sleep.missing_in_b), 1)
        self.assertEqual(len(report.sleep.missing_in_a), 1)
        self.assertTrue(report.sleep.boundary_or_correction_change)
        self.assertEqual(report.sleep.missing_in_b[0].end_unix, BASE_UNIX + 28800)

    # 5. Incomplete reconciliation never publishes a fabricated result.

    def test_incomplete_archive_reconciliation_never_passes(self):
        session = sleep_session(BASE_UNIX, BASE_UNIX, BASE_UNIX + 28800)
        # Neither snapshot has raw history or day metrics: reconciliation
        # cannot certify a result, so it must never publish PASS.
        a = make_snapshot(self.tmp, "pre", [], [session], dict(self.manifest))
        b = make_snapshot(self.tmp, "post", [], [session], dict(self.manifest))
        self._set_days(a, [])
        self._set_days(b, [])

        report = verify(str(a), str(b))
        self.assertEqual(report.exit_code, EXIT_INCONCLUSIVE)
        self.assertNotEqual(report.overall, "PASS")
        completeness = next(c for c in report.checks if c.name == "snapshot_completeness")
        self.assertEqual(completeness.status, "INCONCLUSIVE")
        self.assertTrue(completeness.details["missing_evidence"])

    # 6. Repeated app launches stay consistent.

    def test_repeated_app_launches_stay_consistent(self):
        session = sleep_session(BASE_UNIX, BASE_UNIX, BASE_UNIX + 28800)
        a = self._snapshot("launch-1", [session], manifest=self.manifest)
        b = self._snapshot("launch-2", [session], manifest=self.manifest)

        reports = [verify(str(a), str(b)) for _ in range(3)]
        for report in reports:
            self.assertEqual(report.exit_code, EXIT_PASS)
        first = reports[0].to_dict()
        for report in reports[1:]:
            self.assertEqual(report.to_dict(), first)


if __name__ == "__main__":
    unittest.main()
