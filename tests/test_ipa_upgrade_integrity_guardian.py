"""Deterministic adversarial tests for the IPA Upgrade Integrity Guardian V1.

Builds native-shaped STRAP snapshots patterned on the real persistence schema
(PersistenceDiagnostics.swift, SleepRecoveryVault.swift, HistoryDatabase.swift):

* manifest.json  — formatVersion=1, purpose="strap-upgrade-integrity",
  bundleIdentifier, build, algorithmVersion
* history.sqlite — history_sample(unix INTEGER PRIMARY KEY, payload BLOB)
* persisted-records.plist — binary plist whose values are Swift Data (JSON
  bytes) for strap.days.v1, strap.capture.summary.v1, strap.sleep.analysis.v1,
  strap.hrv.v1, strap.rhr.v1, strap.recovery.v1, strap.strain.v1
* sleep-recovery/  — vault key-digest.json files holding CaptureSummary
  payloads (nested sleepSessions array), NOT individual session JSON objects
* device-identity.json — optional trustworthy source-identity sidecar

Covers all 7 acceptance scenarios plus every P0/P1 review finding:

1. Identical snapshots -> PASS
2. Historical record loss -> FAIL
3. Same row count, modified records -> FAIL
4. Unexpected sleep onset shift -> FAIL
5. Preserved manual corrections -> PASS
6. Explicitly authorized migration (scoped allowlist) -> PASS
7. Invalid / unrelated snapshots -> FAIL / INCONCLUSIVE
8. Missing device-identity sidecar -> INCONCLUSIVE
9. Missing required evidence -> INCONCLUSIVE, never PASS
10. Changed recovery / HRV / RHR / strain (incl. legitimate zero) -> FAIL
11. Changed metric source -> FAIL
12. Lost manual correction -> FAIL
13. Absent / invalid required evidence -> INCONCLUSIVE
14. Non-finite JSON numbers rejected -> INCONCLUSIVE / FAIL
15. Duplicate JSON keys rejected -> INCONCLUSIVE / FAIL
16. Lossless canonicalization: float changes not hidden by rounding -> FAIL
17. Output path safety: cannot overwrite input snapshot -> FAIL
18. Authorized version-only migration with valid evidence -> PASS
19. Unauthorized version bump (marker present but not allowlisted) -> FAIL
"""

from __future__ import annotations

import hashlib
import json
import math
import plistlib
import sqlite3
import sys
import tempfile
import unittest
from pathlib import Path
from typing import Any

TOOLS_DIR = Path(__file__).resolve().parents[1] / "tools"
sys.path.insert(0, str(TOOLS_DIR))

from ipa_upgrade_integrity_guardian import (  # noqa: E402
    verify,
    EXIT_PASS,
    EXIT_FAIL,
    EXIT_INCONCLUSIVE,
)

BASE_UNIX = 1_700_000_000
SLEEP_CORRECTION_KEY = "strap.sleep.time.corrections.v1"


# --------------------------------------------------------------------------- #
# Native-shaped snapshot fixture builders
# --------------------------------------------------------------------------- #
def _payload(heart_rate: int, unix: int, **extra: Any) -> bytes:
    record: dict[str, Any] = {
        "header": {"version": 18, "flags": 0x80, "recordIndex": 1, "unix": unix, "subsecQ15": 0},
        "heartRate": heart_rate,
        "rrIntervalsMS": [],
        "sleepStateByte": 2,
        "sleepState": 2,
    }
    record.update(extra)
    return json.dumps(record, sort_keys=True).encode("utf-8")


def _plist_data_value(obj: Any) -> bytes:
    """Encode a Python object as Swift Data (JSON bytes) for a plist value."""
    return json.dumps(obj, sort_keys=True).encode("utf-8")


def _digest(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def _capture_summary(
    sample_count: int = 5,
    first_unix: int = BASE_UNIX,
    last_unix: int = BASE_UNIX + 4,
    hrv: float = 42.5,
    rhr: float = 55.0,
    strain: float = 8.5,
    sleep_sessions: list[dict[str, Any]] | None = None,
    resting_heart_rate: float | None = 55.0,
) -> dict[str, Any]:
    """Build a CaptureSummary-shaped dict (native vault / plist payload)."""
    return {
        "sampleCount": sample_count,
        "wearingCount": sample_count,
        "firstUnix": first_unix,
        "lastUnix": last_unix,
        "spanSeconds": last_unix - first_unix,
        "lastHeartRate": 60,
        "heartRateMin": 55,
        "heartRateMax": 65,
        "heartRateMean": 60.0,
        "heartRateSeries": [60.0] * sample_count,
        "restingHeartRate": resting_heart_rate,
        "hrv": {"ln_rmssd": hrv, "rmssd_ms": round(math.exp(min(hrv, 700)), 4) if hrv < 700 else 0.0, "nn_beats": 100, "beats": 100},
        "hrvWindowSeconds": 300,
        "respiration": {"breathsPerMinute": 14.0},
        "spo2": {"candidatePct": 98, "candidateKind": "pct"},
        "sleepPeriods": [
            {"startUnix": first_unix, "endUnix": last_unix, "quietFraction": 0.9, "meanHR": 55.0, "wakeEvents": 0}
        ],
        "sleepStaging": {
            "segments": [],
            "deepMinutes": 120.0,
            "lightMinutes": 180.0,
            "remMinutes": 90.0,
            "wakeMinutes": 30.0,
            "epochs": 420,
            "hrCoverage": 1.0,
            "reason": None,
        },
        "sleepSessions": sleep_sessions or [],
    }


def _sleep_session(
    source_start: int,
    start: int,
    end: int,
    version: int = 14,
    edited: bool = False,
    tz: str | None = "America/New_York",
    lifecycle: str | None = None,
) -> dict[str, Any]:
    return {
        "sourceStartUnix": source_start,
        "startUnix": start,
        "endUnix": end,
        "version": version,
        "isEdited": edited,
        "timezoneIdentifier": tz,
        "lifecycleID": lifecycle or f"{source_start}-{end}",
    }


def make_snapshot(
    root: Path,
    name: str,
    records: list[tuple[int, dict[str, Any]]],
    *,
    manifest: dict[str, Any] | None = None,
    plist_records: dict[str, Any] | None = None,
    vault_summaries: list[dict[str, Any]] | None = None,
    identity_sidecar: dict[str, Any] | None = None,
    write_corrupt_db: bool = False,
    write_corrupt_plist: bool = False,
    raw_db_payloads: dict[int, bytes] | None = None,
) -> Path:
    """Build a native-shaped STRAP snapshot directory (read-only files)."""
    snap = root / name
    snap.mkdir(parents=True, exist_ok=True)

    # --- history.sqlite ---
    db = snap / "history.sqlite"
    conn = sqlite3.connect(str(db))
    try:
        conn.execute("CREATE TABLE history_sample (unix INTEGER PRIMARY KEY, payload BLOB NOT NULL)")
        if raw_db_payloads:
            for unix, payload in raw_db_payloads.items():
                conn.execute("INSERT INTO history_sample (unix, payload) VALUES (?, ?)", (unix, payload))
        else:
            for unix, pl in records:
                conn.execute(
                    "INSERT INTO history_sample (unix, payload) VALUES (?, ?)",
                    (unix, json.dumps(pl, sort_keys=True).encode("utf-8")),
                )
        conn.commit()
    finally:
        conn.close()
    if write_corrupt_db:
        # Overwrite the SQLite header so the file is no longer a valid database.
        with open(db, "r+b") as f:
            f.write(b"NOT_A_SQLITE_DATABASE!!!!!!!!!!!!")

    # --- persisted-records.plist ---
    if plist_records is not None:
        encoded: dict[str, Any] = {}
        for key, value in plist_records.items():
            if isinstance(value, (dict, list)):
                encoded[key] = _plist_data_value(value)
            else:
                encoded[key] = value
        plist_path = snap / "persisted-records.plist"
        plist_path.write_bytes(plistlib.dumps(encoded, fmt=plistlib.FMT_BINARY))
        if write_corrupt_plist:
            with open(plist_path, "ab") as f:
                f.write(b"CORRUPT")

    # --- sleep-recovery vault ---
    if vault_summaries:
        vault = snap / "sleep-recovery"
        vault.mkdir(parents=True, exist_ok=True)
        for idx, summary in enumerate(vault_summaries):
            fname = f"strap.capture.summary.v1-{_digest(json.dumps(summary, sort_keys=True).encode())[:12]}.json"
            (vault / fname).write_text(json.dumps(summary, sort_keys=True), encoding="utf-8")

    # --- manifest ---
    if manifest is None:
        manifest = {
            "formatVersion": 1,
            "purpose": "strap-upgrade-integrity",
            "bundleIdentifier": "com.strap.app",
            "build": "b1",
            "algorithmVersion": 14,
            "device_id": "dev-1",
        }
    (snap / "manifest.json").write_text(json.dumps(manifest, sort_keys=True), encoding="utf-8")

    # --- device-identity sidecar ---
    if identity_sidecar is not None:
        (snap / "device-identity.json").write_text(
            json.dumps(identity_sidecar, sort_keys=True), encoding="utf-8"
        )

    return snap


def default_manifest(algorithm_version: int = 14, device_id: str = "dev-1", build: str = "b1") -> dict[str, Any]:
    return {
        "formatVersion": 1,
        "purpose": "strap-upgrade-integrity",
        "bundleIdentifier": "com.strap.app",
        "build": build,
        "algorithmVersion": algorithm_version,
        "device_id": device_id,
    }


def default_identity(device_id: str = "dev-1", provenance: str = "pre-upgrade") -> dict[str, Any]:
    return {"device_id": device_id, "provenance": provenance}


def default_plist_records(
    hrv: float = 42.5,
    rhr: float = 55.0,
    strain: float = 8.5,
    recovery_score: float = 72.0,
    sleep_sessions: list[dict[str, Any]] | None = None,
) -> dict[str, Any]:
    sessions = sleep_sessions or [
        _sleep_session(BASE_UNIX, BASE_UNIX, BASE_UNIX + 28800, version=14, edited=False)
    ]
    return {
        "strap.days.v1": _plist_data_value(
            {"days": [{"date": "2023-11-01", "score": 80}]}
        ),
        "strap.capture.summary.v1": _capture_summary(
            hrv=hrv, rhr=rhr, strain=strain, sleep_sessions=sessions
        ),
        "strap.sleep.analysis.v1": _capture_summary(
            hrv=hrv, rhr=rhr, strain=strain, sleep_sessions=sessions
        ),
        "strap.hrv.v1": _plist_data_value(
            {"name": "hrv", "date": "2023-11-01", "value": hrv, "source": "band"}
        ),
        "strap.rhr.v1": _plist_data_value(
            {"name": "rhr", "date": "2023-11-01", "value": rhr, "source": "band"}
        ),
        "strap.recovery.v1": _plist_data_value(
            {"name": "recovery", "date": "2023-11-01", "value": recovery_score, "source": "band"}
        ),
        "strap.strain.v1": _plist_data_value(
            {"name": "strain", "date": "2023-11-01", "value": strain, "source": "band"}
        ),
        SLEEP_CORRECTION_KEY: _plist_data_value(
            {str(BASE_UNIX): [BASE_UNIX, BASE_UNIX + 28800]}
        ),
    }


# --------------------------------------------------------------------------- #
# Tests
# --------------------------------------------------------------------------- #
class TestIPAUpgradeIntegrityGuardian(unittest.TestCase):
    def setUp(self):
        self.tmp = Path(tempfile.mkdtemp(prefix="ipa-guardian-"))

    def _code(self, a: Path, b: Path) -> int:
        return verify(str(a), str(b)).exit_code

    # ---- Acceptance scenario 1: identical snapshots -> PASS ----
    def test_identical_snapshots_pass(self):
        records = [(BASE_UNIX + i, {"heartRate": 60 + i}) for i in range(5)]
        sessions = [_sleep_session(BASE_UNIX, BASE_UNIX, BASE_UNIX + 28800, version=14)]
        plist = default_plist_records(sleep_sessions=sessions)
        ident = default_identity()
        manifest = default_manifest()
        a = make_snapshot(
            self.tmp, "pre", records, manifest=manifest, plist_records=plist,
            vault_summaries=[_capture_summary(sleep_sessions=sessions)], identity_sidecar=ident,
        )
        b = make_snapshot(
            self.tmp, "post", records, manifest=dict(manifest), plist_records=dict(plist),
            vault_summaries=[_capture_summary(sleep_sessions=sessions)], identity_sidecar=dict(ident),
        )
        self.assertEqual(self._code(a, b), EXIT_PASS)

    # ---- Acceptance scenario 2: historical record loss -> FAIL ----
    def test_historical_record_loss_fail(self):
        pre_records = [(BASE_UNIX + i, {"heartRate": 60 + i}) for i in range(5)]
        post_records = pre_records[:3]
        sessions = [_sleep_session(BASE_UNIX, BASE_UNIX, BASE_UNIX + 28800, version=14)]
        plist = default_plist_records(sleep_sessions=sessions)
        ident = default_identity()
        manifest = default_manifest()
        a = make_snapshot(
            self.tmp, "pre", pre_records, manifest=manifest, plist_records=plist,
            vault_summaries=[_capture_summary(sleep_sessions=sessions)], identity_sidecar=ident,
        )
        b = make_snapshot(
            self.tmp, "post", post_records, manifest=dict(manifest), plist_records=dict(plist),
            vault_summaries=[_capture_summary(sleep_sessions=sessions)], identity_sidecar=dict(ident),
        )
        self.assertEqual(self._code(a, b), EXIT_FAIL)
        report = verify(str(a), str(b))
        self.assertEqual(len(report.historical.missing), 2)

    # ---- Acceptance scenario 3: same row count, modified records -> FAIL ----
    def test_same_row_count_modified_records_fail(self):
        pre_records = [(BASE_UNIX + i, {"heartRate": 60 + i}) for i in range(5)]
        post_records = [(BASE_UNIX + i, {"heartRate": 90 + i}) for i in range(5)]
        sessions = [_sleep_session(BASE_UNIX, BASE_UNIX, BASE_UNIX + 28800, version=14)]
        plist = default_plist_records(sleep_sessions=sessions)
        ident = default_identity()
        manifest = default_manifest()
        a = make_snapshot(
            self.tmp, "pre", pre_records, manifest=manifest, plist_records=plist,
            vault_summaries=[_capture_summary(sleep_sessions=sessions)], identity_sidecar=ident,
        )
        b = make_snapshot(
            self.tmp, "post", post_records, manifest=dict(manifest), plist_records=dict(plist),
            vault_summaries=[_capture_summary(sleep_sessions=sessions)], identity_sidecar=dict(ident),
        )
        self.assertEqual(self._code(a, b), EXIT_FAIL)
        report = verify(str(a), str(b))
        self.assertEqual(len(report.historical.modified), 5)
        self.assertEqual(report.historical.missing, [])
        self.assertEqual(report.historical.added, [])

    # ---- Acceptance scenario 4: unexpected sleep onset shift -> FAIL ----
    def test_unexpected_sleep_onset_shift_fail(self):
        records = [(BASE_UNIX + i, {"heartRate": 60}) for i in range(3)]
        pre_sessions = [_sleep_session(BASE_UNIX, BASE_UNIX, BASE_UNIX + 28800, version=14)]
        post_sessions = [_sleep_session(BASE_UNIX, BASE_UNIX + 900, BASE_UNIX + 28800, version=14)]
        plist_a = default_plist_records(sleep_sessions=pre_sessions)
        plist_b = default_plist_records(sleep_sessions=post_sessions)
        vault_a = [_capture_summary(sleep_sessions=pre_sessions)]
        vault_b = [_capture_summary(sleep_sessions=post_sessions)]
        ident = default_identity()
        manifest = default_manifest()
        a = make_snapshot(
            self.tmp, "pre", records, manifest=manifest, plist_records=plist_a,
            vault_summaries=vault_a, identity_sidecar=ident,
        )
        b = make_snapshot(
            self.tmp, "post", records, manifest=dict(manifest), plist_records=plist_b,
            vault_summaries=vault_b, identity_sidecar=dict(ident),
        )
        self.assertEqual(self._code(a, b), EXIT_FAIL)
        report = verify(str(a), str(b))
        changed = [d for _, _, d in report.sleep.matched if d]
        self.assertGreaterEqual(len(changed), 1)
        self.assertTrue(any("onset shift" in reason for d in changed for reason, _ in d))

    # ---- Acceptance scenario 5: preserved manual corrections -> PASS ----
    def test_preserved_manual_corrections_pass(self):
        records = [(BASE_UNIX + i, {"heartRate": 60}) for i in range(3)]
        session = _sleep_session(BASE_UNIX, BASE_UNIX + 3600, BASE_UNIX + 32400, version=14, edited=True)
        plist = default_plist_records(sleep_sessions=[session])
        ident = default_identity()
        manifest = default_manifest()
        a = make_snapshot(
            self.tmp, "pre", records, manifest=manifest, plist_records=plist,
            vault_summaries=[_capture_summary(sleep_sessions=[session])], identity_sidecar=ident,
        )
        b = make_snapshot(
            self.tmp, "post", records, manifest=dict(manifest), plist_records=dict(plist),
            vault_summaries=[_capture_summary(sleep_sessions=[dict(session)])], identity_sidecar=dict(ident),
        )
        self.assertEqual(self._code(a, b), EXIT_PASS)
        report = verify(str(a), str(b))
        self.assertEqual(len(report.sleep.matched), 1)
        self.assertEqual(report.sleep.matched[0][2], [])

    # ---- Acceptance scenario 6: explicitly authorized migration (scoped) -> PASS ----
    def test_explicitly_authorized_migration_pass(self):
        records = [(BASE_UNIX + i, {"heartRate": 60}) for i in range(3)]
        pre_sessions = [_sleep_session(BASE_UNIX, BASE_UNIX, BASE_UNIX + 28800, version=14)]
        post_sessions = [_sleep_session(BASE_UNIX, BASE_UNIX, BASE_UNIX + 28800, version=15)]
        plist_a = default_plist_records(sleep_sessions=pre_sessions)
        plist_b = default_plist_records(sleep_sessions=post_sessions, hrv=42.5, rhr=55.0, strain=8.5)
        ident_a = default_identity(provenance="pre-upgrade")
        ident_b = default_identity(provenance="post-upgrade")
        manifest_a = default_manifest(algorithm_version=14, build="b1")
        manifest_b = default_manifest(algorithm_version=15, build="b2")
        manifest_b["authorizedMigration"] = True
        a = make_snapshot(
            self.tmp, "pre", records, manifest=manifest_a, plist_records=plist_a,
            vault_summaries=[_capture_summary(sleep_sessions=pre_sessions)], identity_sidecar=ident_a,
        )
        b = make_snapshot(
            self.tmp, "post", records, manifest=manifest_b, plist_records=plist_b,
            vault_summaries=[_capture_summary(sleep_sessions=post_sessions)], identity_sidecar=ident_b,
        )
        transitions = [{"from": 14, "to": 15, "scope": ["sleepStaging"]}]
        self.assertEqual(verify(str(a), str(b), allowed_transitions=transitions).exit_code, EXIT_PASS)
        report = verify(str(a), str(b), allowed_transitions=transitions)
        self.assertTrue(report.migration["migration_valid"])

    # ---- Acceptance scenario 7: invalid / unrelated snapshots -> FAIL ----
    def test_unrelated_snapshots_rejected(self):
        records = [(BASE_UNIX + i, {"heartRate": 60}) for i in range(3)]
        ident_a = default_identity(device_id="dev-a")
        ident_b = default_identity(device_id="dev-b")
        manifest_a = default_manifest(device_id="dev-a")
        manifest_b = default_manifest(device_id="dev-b")
        a = make_snapshot(
            self.tmp, "pre", records, manifest=manifest_a, plist_records=default_plist_records(),
            identity_sidecar=ident_a,
        )
        b = make_snapshot(
            self.tmp, "post", records, manifest=manifest_b, plist_records=default_plist_records(),
            identity_sidecar=ident_b,
        )
        self.assertEqual(self._code(a, b), EXIT_FAIL)

    # ---- P0: missing device-identity sidecar -> INCONCLUSIVE ----
    def test_missing_device_identity_inconclusive(self):
        records = [(BASE_UNIX + i, {"heartRate": 60}) for i in range(3)]
        manifest_a = default_manifest(device_id="dev-1")
        manifest_b = default_manifest(device_id="dev-1")
        a = make_snapshot(self.tmp, "pre", records, manifest=manifest_a, plist_records=default_plist_records())
        b = make_snapshot(self.tmp, "post", records, manifest=manifest_b, plist_records=default_plist_records())
        self.assertEqual(self._code(a, b), EXIT_INCONCLUSIVE)

    # ---- P0: missing required evidence -> INCONCLUSIVE, never PASS ----
    def test_missing_required_evidence_inconclusive(self):
        records = [(BASE_UNIX + i, {"heartRate": 60}) for i in range(3)]
        ident = default_identity()
        manifest = default_manifest()
        a = make_snapshot(
            self.tmp, "pre", records, manifest=manifest, plist_records=default_plist_records(), identity_sidecar=ident,
        )
        b = make_snapshot(self.tmp, "post", [], manifest=manifest, identity_sidecar=dict(ident))
        self.assertEqual(self._code(a, b), EXIT_INCONCLUSIVE)

    # ---- P0: changed recovery / HRV / RHR / strain -> FAIL ----
    def test_changed_metrics_fail(self):
        records = [(BASE_UNIX + i, {"heartRate": 60}) for i in range(3)]
        sessions = [_sleep_session(BASE_UNIX, BASE_UNIX, BASE_UNIX + 28800, version=14)]
        plist_a = default_plist_records(hrv=42.5, rhr=55.0, strain=8.5, recovery_score=72.0, sleep_sessions=sessions)
        plist_b = default_plist_records(hrv=50.0, rhr=60.0, strain=12.0, recovery_score=45.0, sleep_sessions=sessions)
        ident = default_identity()
        manifest = default_manifest()
        a = make_snapshot(self.tmp, "pre", records, manifest=manifest, plist_records=plist_a, identity_sidecar=ident)
        b = make_snapshot(self.tmp, "post", records, manifest=dict(manifest), plist_records=plist_b, identity_sidecar=dict(ident))
        self.assertEqual(self._code(a, b), EXIT_FAIL)
        report = verify(str(a), str(b))
        changed = [m for m in report.metrics if m.has_unintended_change]
        self.assertGreaterEqual(len(changed), 1)

    # ---- P0: legitimate zero strain is not ignored -> FAIL if changed ----
    def test_zero_strain_not_ignored(self):
        records = [(BASE_UNIX + i, {"heartRate": 60}) for i in range(3)]
        sessions = [_sleep_session(BASE_UNIX, BASE_UNIX, BASE_UNIX + 28800, version=14)]
        plist_a = default_plist_records(strain=8.5, sleep_sessions=sessions)
        plist_b = default_plist_records(strain=0.0, sleep_sessions=sessions)
        ident = default_identity()
        manifest = default_manifest()
        a = make_snapshot(self.tmp, "pre", records, manifest=manifest, plist_records=plist_a, identity_sidecar=ident)
        b = make_snapshot(self.tmp, "post", records, manifest=dict(manifest), plist_records=plist_b, identity_sidecar=dict(ident))
        self.assertEqual(self._code(a, b), EXIT_FAIL)

    # ---- P0: changed metric source -> FAIL ----
    def test_changed_metric_source_fail(self):
        records = [(BASE_UNIX + i, {"heartRate": 60}) for i in range(3)]
        sessions = [_sleep_session(BASE_UNIX, BASE_UNIX, BASE_UNIX + 28800, version=14)]
        plist_a = default_plist_records(sleep_sessions=sessions)
        plist_b = {
            "strap.hrv.v1": _plist_data_value(
                {"name": "hrv", "date": "2023-11-01", "value": 42.5, "source": "phone"}
            ),
        }
        ident = default_identity()
        manifest = default_manifest()
        a = make_snapshot(self.tmp, "pre", records, manifest=manifest, plist_records=plist_a, identity_sidecar=ident)
        b = make_snapshot(self.tmp, "post", records, manifest=dict(manifest), plist_records=plist_b, identity_sidecar=dict(ident))
        self.assertEqual(self._code(a, b), EXIT_FAIL)

    # ---- P0: lost manual correction -> FAIL ----
    def test_lost_manual_correction_fail(self):
        records = [(BASE_UNIX + i, {"heartRate": 60}) for i in range(3)]
        pre_session = _sleep_session(BASE_UNIX, BASE_UNIX + 3600, BASE_UNIX + 32400, version=14, edited=True)
        post_session = _sleep_session(BASE_UNIX, BASE_UNIX + 3600, BASE_UNIX + 32400, version=14, edited=False)
        plist_a = default_plist_records(sleep_sessions=[pre_session])
        plist_b = default_plist_records(sleep_sessions=[post_session])
        ident = default_identity()
        manifest = default_manifest()
        a = make_snapshot(
            self.tmp, "pre", records, manifest=manifest, plist_records=plist_a,
            vault_summaries=[_capture_summary(sleep_sessions=[pre_session])], identity_sidecar=ident,
        )
        b = make_snapshot(
            self.tmp, "post", records, manifest=dict(manifest), plist_records=plist_b,
            vault_summaries=[_capture_summary(sleep_sessions=[post_session])], identity_sidecar=dict(ident),
        )
        self.assertEqual(self._code(a, b), EXIT_FAIL)

    # ---- P0: corrupt / invalid DB -> not PASS ----
    def test_corrupt_db_not_pass(self):
        records = [(BASE_UNIX + i, {"heartRate": 60}) for i in range(3)]
        sessions = [_sleep_session(BASE_UNIX, BASE_UNIX, BASE_UNIX + 28800, version=14)]
        plist = default_plist_records(sleep_sessions=sessions)
        ident = default_identity()
        manifest = default_manifest()
        a = make_snapshot(
            self.tmp, "pre", records, manifest=manifest, plist_records=plist,
            write_corrupt_db=True, identity_sidecar=ident,
        )
        b = make_snapshot(
            self.tmp, "post", records, manifest=dict(manifest), plist_records=dict(plist), identity_sidecar=dict(ident),
        )
        code = self._code(a, b)
        self.assertIn(code, (EXIT_FAIL, EXIT_INCONCLUSIVE))

    # ---- P1: lossless canonicalization — float changes not hidden by rounding -> FAIL ----
    def test_lossless_canonicalization_float_change_fail(self):
        records = [(BASE_UNIX, {"heartRate": 60, "dynamicAccelG": 0.123456789})]
        post_records = [(BASE_UNIX, {"heartRate": 60, "dynamicAccelG": 0.123456799})]
        sessions = [_sleep_session(BASE_UNIX, BASE_UNIX, BASE_UNIX + 28800, version=14)]
        plist = default_plist_records(sleep_sessions=sessions)
        ident = default_identity()
        manifest = default_manifest()
        a = make_snapshot(self.tmp, "pre", records, manifest=manifest, plist_records=plist, identity_sidecar=ident)
        b = make_snapshot(self.tmp, "post", post_records, manifest=dict(manifest), plist_records=dict(plist), identity_sidecar=dict(ident))
        self.assertEqual(self._code(a, b), EXIT_FAIL)

    # ---- P1: duplicate JSON keys rejected -> not PASS ----
    def test_duplicate_json_keys_rejected(self):
        dup_payload = b'{"heartRate": 60, "heartRate": 70}'
        snap = self.tmp / "pre"
        snap.mkdir(parents=True, exist_ok=True)
        db = snap / "history.sqlite"
        conn = sqlite3.connect(str(db))
        conn.execute("CREATE TABLE history_sample (unix INTEGER PRIMARY KEY, payload BLOB NOT NULL)")
        conn.execute("INSERT INTO history_sample (unix, payload) VALUES (?, ?)", (BASE_UNIX, dup_payload))
        conn.commit(); conn.close()
        (snap / "manifest.json").write_text(json.dumps(default_manifest(), sort_keys=True))
        (snap / "device-identity.json").write_text(json.dumps(default_identity(), sort_keys=True))

        snap2 = self.tmp / "post"
        snap2.mkdir(parents=True, exist_ok=True)
        db2 = snap2 / "history.sqlite"
        conn2 = sqlite3.connect(str(db2))
        conn2.execute("CREATE TABLE history_sample (unix INTEGER PRIMARY KEY, payload BLOB NOT NULL)")
        conn2.execute("INSERT INTO history_sample (unix, payload) VALUES (?, ?)", (BASE_UNIX, dup_payload))
        conn2.commit(); conn2.close()
        (snap2 / "manifest.json").write_text(json.dumps(default_manifest(), sort_keys=True))
        (snap2 / "device-identity.json").write_text(json.dumps(default_identity(), sort_keys=True))

        code = self._code(snap, snap2)
        self.assertIn(code, (EXIT_FAIL, EXIT_INCONCLUSIVE))

    # ---- P1: non-finite JSON numbers rejected -> not PASS ----
    def test_non_finite_numbers_rejected(self):
        nan_payload = b'{"heartRate": 60, "accel": NaN}'
        snap = self.tmp / "pre"
        snap.mkdir(parents=True, exist_ok=True)
        db = snap / "history.sqlite"
        conn = sqlite3.connect(str(db))
        conn.execute("CREATE TABLE history_sample (unix INTEGER PRIMARY KEY, payload BLOB NOT NULL)")
        conn.execute("INSERT INTO history_sample (unix, payload) VALUES (?, ?)", (BASE_UNIX, nan_payload))
        conn.commit(); conn.close()
        (snap / "manifest.json").write_text(json.dumps(default_manifest(), sort_keys=True))
        (snap / "device-identity.json").write_text(json.dumps(default_identity(), sort_keys=True))

        snap2 = self.tmp / "post"
        snap2.mkdir(parents=True, exist_ok=True)
        db2 = snap2 / "history.sqlite"
        conn2 = sqlite3.connect(str(db2))
        conn2.execute("CREATE TABLE history_sample (unix INTEGER PRIMARY KEY, payload BLOB NOT NULL)")
        conn2.execute("INSERT INTO history_sample (unix, payload) VALUES (?, ?)", (BASE_UNIX, nan_payload))
        conn2.commit(); conn2.close()
        (snap2 / "manifest.json").write_text(json.dumps(default_manifest(), sort_keys=True))
        (snap2 / "device-identity.json").write_text(json.dumps(default_identity(), sort_keys=True))

        code = self._code(snap, snap2)
        self.assertIn(code, (EXIT_FAIL, EXIT_INCONCLUSIVE))

    # ---- P1: output path safety — cannot overwrite input snapshot -> FAIL ----
    def test_output_path_safety_fail(self):
        records = [(BASE_UNIX + i, {"heartRate": 60}) for i in range(3)]
        sessions = [_sleep_session(BASE_UNIX, BASE_UNIX, BASE_UNIX + 28800, version=14)]
        plist = default_plist_records(sleep_sessions=sessions)
        ident = default_identity()
        manifest = default_manifest()
        a = make_snapshot(self.tmp, "pre", records, manifest=manifest, plist_records=plist, identity_sidecar=ident)
        b = make_snapshot(self.tmp, "post", records, manifest=dict(manifest), plist_records=dict(plist), identity_sidecar=dict(ident))
        out = str(a / "report.json")
        report = verify(str(a), str(b), output=out)
        self.assertEqual(report.exit_code, EXIT_FAIL)
        self.assertTrue(any("output path" in str(c.details.get("reason", "")) for c in report.checks))

    # ---- P1: authorized version-only migration with valid evidence -> PASS ----
    def test_authorized_version_only_migration_pass(self):
        records = [(BASE_UNIX + i, {"heartRate": 60}) for i in range(3)]
        pre_sessions = [_sleep_session(BASE_UNIX, BASE_UNIX, BASE_UNIX + 28800, version=14)]
        post_sessions = [_sleep_session(BASE_UNIX, BASE_UNIX, BASE_UNIX + 28800, version=15)]
        plist_a = default_plist_records(sleep_sessions=pre_sessions)
        plist_b = default_plist_records(sleep_sessions=post_sessions, hrv=42.5, rhr=55.0, strain=8.5)
        ident_a = default_identity(provenance="pre-upgrade")
        ident_b = default_identity(provenance="post-upgrade")
        manifest_a = default_manifest(algorithm_version=14, build="b1")
        manifest_b = default_manifest(algorithm_version=15, build="b2")
        manifest_b["authorizedMigration"] = True
        a = make_snapshot(
            self.tmp, "pre", records, manifest=manifest_a, plist_records=plist_a,
            vault_summaries=[_capture_summary(sleep_sessions=pre_sessions)], identity_sidecar=ident_a,
        )
        b = make_snapshot(
            self.tmp, "post", records, manifest=manifest_b, plist_records=plist_b,
            vault_summaries=[_capture_summary(sleep_sessions=post_sessions)], identity_sidecar=ident_b,
        )
        transitions = [{"from": 14, "to": 15, "scope": ["sleepStaging"]}]
        self.assertEqual(verify(str(a), str(b), allowed_transitions=transitions).exit_code, EXIT_PASS)

    # ---- Unauthorized version bump (marker present but not allowlisted) -> FAIL ----
    def test_unauthorized_version_bump_fail(self):
        records = [(BASE_UNIX + i, {"heartRate": 60}) for i in range(3)]
        pre_sessions = [_sleep_session(BASE_UNIX, BASE_UNIX, BASE_UNIX + 28800, version=14)]
        post_sessions = [_sleep_session(BASE_UNIX, BASE_UNIX, BASE_UNIX + 28800, version=16)]
        plist_a = default_plist_records(sleep_sessions=pre_sessions)
        plist_b = default_plist_records(sleep_sessions=post_sessions)
        ident = default_identity()
        manifest_a = default_manifest(algorithm_version=14, build="b1")
        manifest_b = default_manifest(algorithm_version=16, build="b3")
        manifest_b["authorizedMigration"] = True
        a = make_snapshot(self.tmp, "pre", records, manifest=manifest_a, plist_records=plist_a, identity_sidecar=ident)
        b = make_snapshot(self.tmp, "post", records, manifest=manifest_b, plist_records=plist_b, identity_sidecar=dict(ident))
        transitions = [{"from": 14, "to": 15, "scope": ["sleepStaging"]}]
        self.assertEqual(verify(str(a), str(b), allowed_transitions=transitions).exit_code, EXIT_FAIL)


if __name__ == "__main__":
    unittest.main()
