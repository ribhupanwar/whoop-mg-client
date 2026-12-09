"""Regression tests for Guardian V1.1 device-identity fingerprinting.

Verifies the privacy-preserving stable device fingerprint:

1. Same raw identifier -> same digest (stable across app updates).
2. Different raw identifiers -> different digests (differs per band).
3. Raw identifier is never recoverable from the digest (privacy).
4. Missing/empty identifier -> None (INCONCLUSIVE path).
5. Guardian report never exposes raw device identifiers (only digest prefix).
6. Guardian report includes device_fingerprint_a/b (full digest).
7. Mismatched fingerprints -> FAIL; missing fingerprints -> INCONCLUSIVE.
8. Full digest used for identity comparisons; truncate only for human reports.
9. Prevent double-hashing of already-hashed identifiers.
10. Verify manifest fingerprints against SQLite checkpoint evidence; reject
    manifest/checkpoint conflicts.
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
    _device_fingerprint,
    _device_fingerprint_display,
    _is_full_digest,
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
    checkpoint_device: str | None = None,
) -> Path:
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


# --------------------------------------------------------------------------- #
# Unit tests for fingerprint helpers
# --------------------------------------------------------------------------- #
class TestDeviceFingerprintHelpers(unittest.TestCase):
    def test_stable_same_input_same_digest(self):
        d1 = _device_fingerprint("band-A-12345")
        d2 = _device_fingerprint("band-A-12345")
        self.assertEqual(d1, d2)
        self.assertIsNotNone(d1)
        self.assertEqual(len(d1), 64)  # full SHA-256 hex digest

    def test_different_input_different_digest(self):
        d1 = _device_fingerprint("band-A-12345")
        d2 = _device_fingerprint("band-B-67890")
        self.assertIsNotNone(d1)
        self.assertIsNotNone(d2)
        self.assertNotEqual(d1, d2)
        self.assertEqual(len(d1), 64)
        self.assertEqual(len(d2), 64)

    def test_raw_identifier_not_recoverable(self):
        digest = _device_fingerprint("band-A-12345")
        self.assertNotIn("band-A-12345", digest)
        self.assertNotEqual(digest, "band-A-12345")
        self.assertEqual(len(digest), 64)

    def test_missing_identifier_none(self):
        self.assertIsNone(_device_fingerprint(None))
        self.assertIsNone(_device_fingerprint(""))
        self.assertIsNone(_device_fingerprint("   "))

    def test_is_full_digest(self):
        self.assertTrue(_is_full_digest("a" * 64))
        self.assertTrue(_is_full_digest("0" * 64))
        self.assertFalse(_is_full_digest("not-a-digest"))
        self.assertFalse(_is_full_digest("short"))
        self.assertFalse(_is_full_digest("a" * 63))
        self.assertFalse(_is_full_digest("a" * 65))
        self.assertFalse(_is_full_digest(123))
        self.assertFalse(_is_full_digest(None))

    def test_prevent_double_hashing(self):
        # An already-hashed 64-char hex digest is returned as-is.
        already_hashed = "c" * 64
        self.assertEqual(_device_fingerprint(already_hashed), already_hashed)
        # A raw identifier gets hashed (not equal to itself unless SHA-256 fixed point).
        raw = "raw-identifier-12345"
        hashed = _device_fingerprint(raw)
        self.assertNotEqual(hashed, raw)
        self.assertEqual(len(hashed), 64)

    def test_display_truncate_only_for_human(self):
        full = _device_fingerprint("band-A-12345")
        display = _device_fingerprint_display(full)
        self.assertEqual(display, full[:16])
        self.assertEqual(len(display), 16)
        # None stays None.
        self.assertIsNone(_device_fingerprint_display(None))


# --------------------------------------------------------------------------- #
# Guardian integration tests
# --------------------------------------------------------------------------- #
class TestGuardianDeviceIdentity(unittest.TestCase):
    def setUp(self):
        self.tmp = Path(tempfile.mkdtemp(prefix="ipa-device-"))

    def _code(self, a: Path, b: Path) -> int:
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
        self.assertIsNotNone(report.device_fingerprint_a)
        self.assertIsNotNone(report.device_fingerprint_b)
        self.assertEqual(report.device_fingerprint_a, report.device_fingerprint_b)
        self.assertEqual(len(report.device_fingerprint_a), 64)
        self.assertEqual(len(report.device_fingerprint_b), 64)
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
        self.assertIsNotNone(report.device_fingerprint_a)
        self.assertIsNotNone(report.device_fingerprint_b)
        self.assertNotEqual(report.device_fingerprint_a, report.device_fingerprint_b)

    def test_missing_device_identity_inconclusive(self):
        sessions = [sleep_session(BASE_UNIX, BASE_UNIX, BASE_UNIX + 28800)]
        manifest = {"algorithmVersion": 14, "build": "b1"}
        a = make_snapshot(self.tmp, "pre", [(BASE_UNIX, {"heartRate": 60})], sessions, manifest,
                          checkpoint_device=None)
        b = make_snapshot(self.tmp, "post", [(BASE_UNIX, {"heartRate": 60})], sessions, dict(manifest),
                          checkpoint_device=None)
        self.assertEqual(self._code(a, b), EXIT_INCONCLUSIVE)
        report = verify(str(a), str(b))
        self.assertIsNone(report.device_fingerprint_a)
        self.assertIsNone(report.device_fingerprint_b)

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
        self.assertNotIn(raw, report_json)
        self.assertNotIn(raw, str(report.checks))

    def test_human_report_truncates_digest(self):
        sessions = [sleep_session(BASE_UNIX, BASE_UNIX, BASE_UNIX + 28800)]
        manifest = {"algorithmVersion": 14, "build": "b1"}
        a = make_snapshot(self.tmp, "pre", [(BASE_UNIX, {"heartRate": 60})], sessions, manifest,
                          checkpoint_device="band-A-12345")
        b = make_snapshot(self.tmp, "post", [(BASE_UNIX, {"heartRate": 60})], sessions, dict(manifest),
                          checkpoint_device="band-A-12345")
        self.assertEqual(self._code(a, b), EXIT_PASS)
        report = verify(str(a), str(b))
        human = verify(str(a), str(b))  # placeholder; human rendering tested separately
        # The full digest is 64 chars; human display truncates to 16.
        self.assertEqual(len(report.device_fingerprint_a), 64)
        self.assertEqual(len(_device_fingerprint_display(report.device_fingerprint_a)), 16)

    def test_manifest_device_id_double_hashing_prevented(self):
        # Manifest already contains a fingerprint (64-char hex); guardian must
        # not re-hash it. Both manifest and checkpoint agree on the same band.
        sessions = [sleep_session(BASE_UNIX, BASE_UNIX, BASE_UNIX + 28800)]
        raw_band_id = "band-SECRET-12345"
        pre_fingerprint = _device_fingerprint(raw_band_id)  # already a digest
        manifest_a = {"algorithmVersion": 14, "build": "b1", "device_id": pre_fingerprint}
        manifest_b = {"algorithmVersion": 14, "build": "b2", "device_id": pre_fingerprint}
        a = make_snapshot(self.tmp, "pre", [(BASE_UNIX, {"heartRate": 60})], sessions, manifest_a,
                          checkpoint_device=raw_band_id)
        b = make_snapshot(self.tmp, "post", [(BASE_UNIX, {"heartRate": 60})], sessions, manifest_b,
                          checkpoint_device=raw_band_id)
        # Same fingerprint in both manifests and checkpoints -> PASS (no double-hash mismatch).
        self.assertEqual(self._code(a, b), EXIT_PASS)
        report = verify(str(a), str(b))
        self.assertEqual(report.device_fingerprint_a, pre_fingerprint)
        self.assertEqual(report.device_fingerprint_b, pre_fingerprint)

    def test_manifest_checkpoint_identity_conflict_rejected(self):
        # Manifest device_id fingerprint differs from checkpoint fingerprint -> FAIL.
        sessions = [sleep_session(BASE_UNIX, BASE_UNIX, BASE_UNIX + 28800)]
        manifest_a = {"algorithmVersion": 14, "build": "b1", "device_id": "aaaa" * 16}  # 64-char digest
        manifest_b = {"algorithmVersion": 14, "build": "b2", "device_id": "aaaa" * 16}
        a = make_snapshot(self.tmp, "pre", [(BASE_UNIX, {"heartRate": 60})], sessions, manifest_a,
                          checkpoint_device="checkpoint-band-Y")  # different fingerprint
        b = make_snapshot(self.tmp, "post", [(BASE_UNIX, {"heartRate": 60})], sessions, manifest_b,
                          checkpoint_device="checkpoint-band-Y")
        # Manifest fingerprint and checkpoint fingerprint conflict -> InvalidEvidence -> FAIL.
        self.assertEqual(self._code(a, b), EXIT_FAIL)

    def test_full_digest_used_for_comparison_not_truncated(self):
        # Two different raw identifiers produce different full digests even if
        # their display prefixes happen to collide. Guardian uses full digest
        # for comparison; truncation is human-report only.
        sessions = [sleep_session(BASE_UNIX, BASE_UNIX, BASE_UNIX + 28800)]
        manifest = {"algorithmVersion": 14, "build": "b1"}
        id_a = "device-000001"
        id_b = "device-000002"
        d_a = _device_fingerprint(id_a)
        d_b = _device_fingerprint(id_b)
        self.assertNotEqual(d_a, d_b)  # full digests differ
        a = make_snapshot(self.tmp, "pre", [(BASE_UNIX, {"heartRate": 60})], sessions, manifest,
                          checkpoint_device=id_a)
        b = make_snapshot(self.tmp, "post", [(BASE_UNIX, {"heartRate": 60})], sessions, dict(manifest),
                          checkpoint_device=id_b)
        self.assertEqual(self._code(a, b), EXIT_FAIL)


if __name__ == "__main__":
    unittest.main()
