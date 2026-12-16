"""Regression tests for Guardian V1.1 device-identity fingerprinting.

Verifies the privacy-preserving stable device fingerprint:

1. Same raw identifier -> same digest (stable across app updates).
2. Different raw identifiers -> different digests (differs per band).
3. Raw identifier is not exposed in the digest or report.
4. Missing/empty token -> None (no crash, INCONCLUSIVE path).
5. Guardian report never exposes raw device identifiers (only full hashed tokens).
6. Guardian compatibility check includes identity_hash_a/b (hashed only).
7. Mismatched fingerprints -> FAIL; missing fingerprints -> INCONCLUSIVE.
"""

from __future__ import annotations

import hashlib
import json
import plistlib
import sqlite3
import sys
import tempfile
import unittest
from pathlib import Path

TOOLS_DIR = Path(__file__).resolve().parents[1] / "tools"
sys.path.insert(0, str(TOOLS_DIR))

from ipa_upgrade_integrity_guardian import (  # noqa: E402
    _band_identity_hash,
    BAND_IDENTITY_HASH_PREFIX,
    _identity_token,
    Snapshot,
    render_human,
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


def make_snapshot(root: Path, name: str, records: list[tuple[int, dict]],
                  sleep_sessions: list[dict] | None = None,
                  manifest: dict | None = None,
                  checkpoint_device: str | None = None) -> Path:
    """Build a minimal V1.1-compatible snapshot with optional checkpoint device."""
    snap = root / name
    snap.mkdir(parents=True, exist_ok=True)

    db = snap / "history.sqlite"
    conn = sqlite3.connect(str(db))
    try:
        conn.execute("CREATE TABLE history_sample (unix INTEGER PRIMARY KEY, payload BLOB NOT NULL)")
        conn.execute("CREATE TABLE live_rr_record (source_id TEXT PRIMARY KEY, unix INTEGER NOT NULL, payload BLOB NOT NULL)")
        conn.execute("CREATE TABLE revision_evidence (source TEXT, revision INTEGER, epoch INTEGER, subsec INTEGER, sequence INTEGER, payload BLOB, PRIMARY KEY(source, revision, epoch, subsec, sequence, payload))")
        conn.execute("CREATE TABLE history_sync_checkpoint (id INTEGER PRIMARY KEY, device_identifier TEXT)")
        if checkpoint_device is not None:
            conn.execute("INSERT INTO history_sync_checkpoint VALUES (1, ?)", (checkpoint_device,))
        for unix, pl in records:
            native = json.loads(_payload(pl.get("heartRate", 60), unix))
            native.update(pl)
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
            for s in sessions if s.get("isEdited")
        },
    }
    (snap / "persisted-records.plist").write_bytes(plistlib.dumps(prefs))

    native_manifest = dict(manifest or {})
    native_manifest.update(formatVersion=1, purpose="diagnostics",
                           database={"rows": len(records)})
    _refresh_manifest(snap, native_manifest)
    return snap


def _refresh_manifest(snap: Path, manifest: dict | None = None) -> None:
    if manifest is None:
        manifest = json.loads((snap / "manifest.json").read_text())
    manifest["files"] = []
    for path in sorted(snap.rglob("*")):
        if path.is_file() and path.name != "manifest.json":
            data = path.read_bytes()
            manifest["files"].append({"path": path.relative_to(snap).as_posix(),
                                      "bytes": len(data), "sha256": hashlib.sha256(data).hexdigest()})
    (snap / "manifest.json").write_text(json.dumps(manifest))


def sleep_session(source_start: int, start: int, end: int, version: int = 14,
                  edited: bool = False, tz: str | None = "America/New_York") -> dict:
    return {
        "sourceStartUnix": source_start,
        "startUnix": start,
        "endUnix": end,
        "version": version,
        "isEdited": edited,
        "timezoneIdentifier": tz,
        "lifecycleID": f"{source_start}-{end}",
    }


class TestDeviceFingerprint(unittest.TestCase):
    def test_stable_same_input_same_digest(self):
        d1 = _band_identity_hash("band-A-12345", BAND_IDENTITY_HASH_PREFIX)
        d2 = _band_identity_hash("band-A-12345", BAND_IDENTITY_HASH_PREFIX)
        self.assertEqual(d1, d2)
        self.assertIsNotNone(d1)
        self.assertEqual(len(d1), 64)
        self.assertEqual(d1, hashlib.sha256(b"strap.band.identity.v1:band-a-12345").hexdigest())
        self.assertEqual(d1, _band_identity_hash(" BAND-A-12345 ", BAND_IDENTITY_HASH_PREFIX))

    def test_different_input_different_digest(self):
        d1 = _band_identity_hash("band-A-12345", BAND_IDENTITY_HASH_PREFIX)
        d2 = _band_identity_hash("band-B-67890", BAND_IDENTITY_HASH_PREFIX)
        self.assertIsNotNone(d1)
        self.assertIsNotNone(d2)
        self.assertNotEqual(d1, d2)

    def test_raw_identifier_not_exposed(self):
        digest = _band_identity_hash("band-A-12345", BAND_IDENTITY_HASH_PREFIX)
        self.assertNotIn("band-A-12345", digest)
        self.assertNotEqual(digest, "band-A-12345")

    def test_missing_identifier_none(self):
        missing = Snapshot(Path("."), {}, {}, [], [])
        self.assertEqual(_identity_token(missing), (None, None))
        missing.checkpoint_device_id = ""
        self.assertEqual(_identity_token(missing), (None, None))


class TestGuardianDeviceIdentity(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory(prefix="ipa-device-")
        self.addCleanup(temp.cleanup)
        self.tmp = Path(temp.name)

    @staticmethod
    def _identity_details(report):
        return next(c.details for c in report.checks if c.name == "snapshot_compatibility")

    def _code(self, a: Path, b: Path):
        return verify(str(a), str(b)).exit_code

    def test_matching_checkpoint_fingerprints_pass(self):
        sessions = [sleep_session(BASE_UNIX, BASE_UNIX, BASE_UNIX + 28800)]
        manifest = {"algorithmVersion": 14, "build": "b1"}
        a = make_snapshot(self.tmp, "pre", [(BASE_UNIX, {"heartRate": 60})], sessions, manifest,
                          checkpoint_device="band-A-12345")
        b = make_snapshot(self.tmp, "post", [(BASE_UNIX, {"heartRate": 60})], sessions, dict(manifest),
                          checkpoint_device="band-A-12345")
        self.assertEqual(self._code(a, b), EXIT_PASS)
        report = verify(str(a), str(b))
        self.assertIsNotNone(self._identity_details(report)["identity_hash_a"])
        self.assertIsNotNone(self._identity_details(report)["identity_hash_b"])
        self.assertEqual(self._identity_details(report)["identity_hash_a"], self._identity_details(report)["identity_hash_b"])
        # Raw identifier must not appear anywhere in the JSON report.
        report_json = json.dumps(report.to_dict())
        self.assertNotIn("band-A-12345", report_json)

    def test_mismatched_checkpoint_fingerprints_fail(self):
        sessions = [sleep_session(BASE_UNIX, BASE_UNIX, BASE_UNIX + 28800)]
        manifest = {"algorithmVersion": 14, "build": "b1"}
        a = make_snapshot(self.tmp, "pre", [(BASE_UNIX, {"heartRate": 60})], sessions, manifest,
                          checkpoint_device="band-A-12345")
        b = make_snapshot(self.tmp, "post", [(BASE_UNIX, {"heartRate": 60})], sessions, dict(manifest),
                          checkpoint_device="band-B-67890")
        self.assertEqual(self._code(a, b), EXIT_FAIL)
        report = verify(str(a), str(b))
        self.assertIsNotNone(self._identity_details(report)["identity_hash_a"])
        self.assertIsNotNone(self._identity_details(report)["identity_hash_b"])
        self.assertNotEqual(self._identity_details(report)["identity_hash_a"], self._identity_details(report)["identity_hash_b"])

    def test_missing_device_identity_inconclusive(self):
        sessions = [sleep_session(BASE_UNIX, BASE_UNIX, BASE_UNIX + 28800)]
        manifest = {"algorithmVersion": 14, "build": "b1"}
        a = make_snapshot(self.tmp, "pre", [(BASE_UNIX, {"heartRate": 60})], sessions, manifest,
                          checkpoint_device=None)
        b = make_snapshot(self.tmp, "post", [(BASE_UNIX, {"heartRate": 60})], sessions, dict(manifest),
                          checkpoint_device=None)
        self.assertEqual(self._code(a, b), EXIT_INCONCLUSIVE)
        report = verify(str(a), str(b))
        self.assertIsNone(self._identity_details(report)["identity_hash_a"])
        self.assertIsNone(self._identity_details(report)["identity_hash_b"])

    def test_invalid_checkpoint_identity_fails_closed(self):
        sessions = [sleep_session(BASE_UNIX, BASE_UNIX, BASE_UNIX + 28800)]
        manifest = {"algorithmVersion": 14, "build": "b1"}
        for i, value in enumerate(("", "   ")):
            with self.subTest(value=value):
                a = make_snapshot(self.tmp, f"invalid-{i}", [(BASE_UNIX, {"heartRate": 60})],
                                  sessions, manifest, checkpoint_device=value)
                b = make_snapshot(self.tmp, f"valid-{i}", [(BASE_UNIX, {"heartRate": 60})],
                                  sessions, manifest, checkpoint_device="band-A-12345")
                self.assertEqual(self._code(a, b), EXIT_FAIL)

    def test_one_side_missing_device_identity_inconclusive(self):
        sessions = [sleep_session(BASE_UNIX, BASE_UNIX, BASE_UNIX + 28800)]
        manifest = {"algorithmVersion": 14, "build": "b1"}
        a = make_snapshot(self.tmp, "pre", [(BASE_UNIX, {"heartRate": 60})], sessions, manifest,
                          checkpoint_device="band-A-12345")
        b = make_snapshot(self.tmp, "post", [(BASE_UNIX, {"heartRate": 60})], sessions, dict(manifest),
                          checkpoint_device=None)
        self.assertEqual(self._code(a, b), EXIT_INCONCLUSIVE)

    def test_report_excludes_raw_device_identifier(self):
        sessions = [sleep_session(BASE_UNIX, BASE_UNIX, BASE_UNIX + 28800)]
        manifest = {"algorithmVersion": 14, "build": "b1"}
        raw = "band-SECRET-12345"
        a = make_snapshot(self.tmp, "pre", [(BASE_UNIX, {"heartRate": 60})], sessions, manifest,
                          checkpoint_device=raw)
        b = make_snapshot(self.tmp, "post", [(BASE_UNIX, {"heartRate": 60})], sessions, dict(manifest),
                          checkpoint_device=raw)
        self.assertEqual(self._code(a, b), EXIT_PASS)
        report = verify(str(a), str(b))
        report_json = json.dumps(report.to_dict())
        report_human = render_human(report)
        self.assertNotIn(raw, report_json)
        self.assertNotIn(raw, report_human)
        self.assertNotIn(raw, str(report.checks))


if __name__ == "__main__":
    unittest.main()
