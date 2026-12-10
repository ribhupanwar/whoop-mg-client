"""Guardian V1.1 regression tests for exported hashed band identity evidence.

Mirrors ios/Strap/Analysis/DeviceIdentityEvidence.swift. The exporter writes an
optional `deviceIdentity` block into manifest.json containing only a salted
SHA-256 of the persistent paired-band identifier (UserDefaults key
`strap.band.preferred.id.v1`).

Covered behaviour:

1. Identical exported identity -> PASS.
2. Different band identity -> FAIL.
3. Conflicting exported-vs-checkpoint evidence -> FAIL, whether or not the
   optional `checkpointDeviceIdentifierHash` field is present.
4. Missing identity -> INCONCLUSIVE, never PASS.
5. Legacy archive without the block keeps its original results.
6. Hashed identity is stable across an app-version bump.
7. The raw identifier never enters the manifest.
8. Malformed identity blocks never produce PASS.
9. Only the exact `strap.band.identity.v1:` prefix and a lowercase
   64-character hex digest are accepted; other forms are invalid evidence.

Synthetic fixtures only. No private captures or device data.
"""

from __future__ import annotations

import json
import sys
import tempfile
import unittest
from pathlib import Path

TESTS_DIR = Path(__file__).resolve().parent
sys.path.insert(0, str(TESTS_DIR.parent / "tools"))
sys.path.insert(0, str(TESTS_DIR.parent))

from ipa_upgrade_integrity_guardian import (  # noqa: E402
    BAND_IDENTITY_HASH_PREFIX,
    EXIT_FAIL,
    EXIT_INCONCLUSIVE,
    EXIT_PASS,
    _band_identity_hash,
    verify,
)
from tests.test_ipa_upgrade_integrity_guardian import (  # noqa: E402
    BASE_UNIX,
    _refresh_manifest,
    make_snapshot,
    sleep_session,
)

RAW_BAND_ID = "6F9B1D2C-0A11-4E3D-9C44-5F0A7B8C9D10"
RAW_BAND_ID_B = "11111111-2222-3333-4444-555555555555"


def exported_identity(band_id: str, checkpoint_id: str | None = None,
                      app_version: str = "0.1.0", firmware: str | None = "1.2.3",
                      hash_prefix: str = BAND_IDENTITY_HASH_PREFIX) -> dict:
    """Mirror of the native DeviceIdentityEvidence.Record output."""
    checkpoint = band_id if checkpoint_id is None else checkpoint_id
    return {
        "version": 1,
        "algorithm": "sha256",
        "hashPrefix": hash_prefix,
        "bandIdHash": _band_identity_hash(band_id, hash_prefix),
        "bandIdSource": "userDefaults:strap.band.preferred.id.v1",
        "appVersion": app_version,
        "appBuild": "abc1234",
        "checkpointDeviceIdentifierHash": _band_identity_hash(checkpoint, hash_prefix),
        "checkpointFirmwareRevision": firmware,
    }


def raw_identity(**overrides) -> dict:
    """A well-formed block, with individual fields replaced per test case."""
    block = exported_identity(RAW_BAND_ID)
    block.update(overrides)
    return block


class TestExportedDeviceIdentity(unittest.TestCase):
    """Guardian V1.1 plus exported hashed paired-band identity evidence."""

    def setUp(self):
        self.tmp = Path(tempfile.mkdtemp(prefix="ipa-guardian-identity-"))
        self.rows = [(BASE_UNIX + i, {"heartRate": 60}) for i in range(3)]
        self.sessions = [sleep_session(BASE_UNIX, BASE_UNIX, BASE_UNIX + 28800)]

    def _exit(self, a: Path, b: Path) -> int:
        return verify(str(a), str(b)).exit_code

    def _snap(self, name, identity=None, device_id=RAW_BAND_ID, version=14, build="b1"):
        manifest = {"algorithmVersion": version, "build": build}
        if device_id:
            manifest["deviceId"] = device_id
        if identity is not None:
            manifest["deviceIdentity"] = identity
        snap = make_snapshot(self.tmp, name, self.rows,
                             [dict(s) for s in self.sessions], manifest)
        # The native exporter never writes a raw device id into the manifest;
        # the checkpoint row is the only carrier. Mirror that here.
        stored = json.loads((snap / "manifest.json").read_text())
        stored.pop("deviceId", None)
        _refresh_manifest(snap, stored)
        return snap

    def test_identical_exported_identity_passes(self):
        a = self._snap("a", exported_identity(RAW_BAND_ID))
        b = self._snap("b", exported_identity(RAW_BAND_ID), build="b2")
        self.assertEqual(self._exit(a, b), EXIT_PASS)
        report = verify(str(a), str(b))
        compat = next(c for c in report.checks if c.name == "snapshot_compatibility")
        self.assertEqual(compat.status, "PASS")
        self.assertEqual(compat.details["identity_source_a"],
                         "userDefaults:strap.band.preferred.id.v1")

    def test_different_band_identity_fails(self):
        a = self._snap("a", exported_identity(RAW_BAND_ID))
        b = self._snap("b", exported_identity(RAW_BAND_ID_B), device_id=RAW_BAND_ID_B)
        report = verify(str(a), str(b))
        self.assertEqual(report.exit_code, EXIT_FAIL)
        self.assertEqual(report.overall, "FAIL")
        self.assertTrue(any(c.name == "snapshot_compatibility" and c.status == "FAIL"
                            for c in report.checks))

    def test_report_fingerprints_never_expose_raw_checkpoint_identifier(self):
        a = self._snap("privacy-a", None)
        for name, raw_id, expected in (
            ("same", RAW_BAND_ID, EXIT_PASS),
            ("different", RAW_BAND_ID_B, EXIT_FAIL),
            ("missing", None, EXIT_INCONCLUSIVE),
        ):
            with self.subTest(name=name):
                b = self._snap("privacy-" + name, None, device_id=raw_id)
                report = verify(str(a), str(b))
                self.assertEqual(report.exit_code, expected)
                compat = next(c for c in report.checks if c.name == "snapshot_compatibility")
                self.assertEqual(compat.details["identity_hash_a"],
                                 _band_identity_hash(RAW_BAND_ID, BAND_IDENTITY_HASH_PREFIX))
                expected_b = (_band_identity_hash(raw_id, BAND_IDENTITY_HASH_PREFIX)
                              if raw_id else None)
                self.assertEqual(compat.details["identity_hash_b"], expected_b)
                rendered = json.dumps(report.to_dict()).lower()
                self.assertNotIn(RAW_BAND_ID.lower(), rendered)
                self.assertNotIn(RAW_BAND_ID_B.lower(), rendered)

    def test_conflicting_exported_and_checkpoint_evidence_fails(self):
        # Exported block claims band A while the checkpoint row names band B.
        identity = exported_identity(RAW_BAND_ID, checkpoint_id=RAW_BAND_ID_B)
        a = self._snap("a", exported_identity(RAW_BAND_ID))
        b = self._snap("b", identity, device_id=RAW_BAND_ID_B)
        self.assertEqual(self._exit(a, b), EXIT_FAIL)

    def test_exported_hash_disagreeing_with_checkpoint_hash_fails(self):
        identity = exported_identity(RAW_BAND_ID)
        identity["checkpointDeviceIdentifierHash"] = _band_identity_hash(
            RAW_BAND_ID_B, BAND_IDENTITY_HASH_PREFIX)
        a = self._snap("a", exported_identity(RAW_BAND_ID))
        b = self._snap("b", identity)
        self.assertEqual(self._exit(a, b), EXIT_FAIL)

    def test_missing_identity_is_inconclusive_not_pass(self):
        a = self._snap("a", exported_identity(RAW_BAND_ID))
        unpaired = dict(exported_identity(RAW_BAND_ID))
        unpaired.update(bandIdHash=None, checkpointDeviceIdentifierHash=None,
                        bandIdSource="unpaired")
        b = self._snap("b", unpaired, device_id=None)
        self.assertEqual(self._exit(a, b), EXIT_INCONCLUSIVE)
        report = verify(str(a), str(b))
        self.assertNotEqual(report.exit_code, EXIT_PASS)

    def test_legacy_export_without_identity_block_still_verifies(self):
        a = self._snap("a", None)
        b = self._snap("b", None, build="b2")
        self.assertEqual(self._exit(a, b), EXIT_PASS)
        report = verify(str(a), str(b))
        compat = next(c for c in report.checks if c.name == "snapshot_compatibility")
        self.assertIsNone(compat.details["device_identity_a"])
        self.assertEqual(compat.details["identity_source_a"], "checkpoint device_identifier")

    def test_legacy_export_device_mismatch_still_fails(self):
        a = self._snap("a", None)
        b = self._snap("b", None, device_id=RAW_BAND_ID_B)
        self.assertEqual(self._exit(a, b), EXIT_FAIL)

    def test_legacy_and_new_archive_mix_compares_by_hash(self):
        a = self._snap("a", None)  # pre-upgrade archive, checkpoint identity only
        b = self._snap("b", exported_identity(RAW_BAND_ID), build="b2")
        self.assertEqual(self._exit(a, b), EXIT_PASS)

    def test_hashed_identity_is_stable_across_app_version_bump(self):
        a = self._snap("a", exported_identity(RAW_BAND_ID, app_version="0.1.0"))
        b = self._snap("b", exported_identity(RAW_BAND_ID, app_version="0.2.0"), build="b2")
        report = verify(str(a), str(b))
        self.assertEqual(report.exit_code, EXIT_PASS)
        compat = next(c for c in report.checks if c.name == "snapshot_compatibility")
        self.assertEqual(compat.details["identity_hash_a"], compat.details["identity_hash_b"])

    def test_hashed_identity_is_case_and_space_stable(self):
        a = self._snap("a", exported_identity(RAW_BAND_ID))
        b = self._snap("b", exported_identity("  " + RAW_BAND_ID.lower() + " "))
        self.assertEqual(self._exit(a, b), EXIT_PASS)

    def test_raw_identifier_never_appears_in_export(self):
        snap = self._snap("a", exported_identity(RAW_BAND_ID))
        manifest_text = (snap / "manifest.json").read_text()
        self.assertNotIn(RAW_BAND_ID, manifest_text)
        self.assertNotIn(RAW_BAND_ID.lower(), manifest_text.lower())
        identity = json.loads(manifest_text)["deviceIdentity"]
        self.assertEqual(len(identity["bandIdHash"]), 64)
        self.assertNotEqual(identity["bandIdHash"], RAW_BAND_ID.lower())

    # -- Cross-checks that do not depend on the optional checkpoint hash -- #
    def test_exported_hash_and_checkpoint_identifier_agree_passes(self):
        # `checkpointDeviceIdentifierHash` is absent; the checkpoint row still
        # carries the raw identifier and must agree with the exported hash.
        identity = raw_identity()
        identity.pop("checkpointDeviceIdentifierHash")
        a = self._snap("a", exported_identity(RAW_BAND_ID))
        b = self._snap("b", identity, build="b2")
        self.assertEqual(self._exit(a, b), EXIT_PASS)

    def test_edited_exported_hash_without_checkpoint_hash_fails(self):
        # The gap: an edited bandIdHash used to pass because the optional
        # checkpointDeviceIdentifierHash was missing.
        identity = raw_identity()
        identity.pop("checkpointDeviceIdentifierHash")
        identity["bandIdHash"] = _band_identity_hash(RAW_BAND_ID_B,
                                                     BAND_IDENTITY_HASH_PREFIX)
        a = self._snap("a", exported_identity(RAW_BAND_ID_B), device_id=RAW_BAND_ID_B)
        b = self._snap("b", identity, device_id=RAW_BAND_ID)  # row names band A
        report = verify(str(a), str(b))
        self.assertEqual(report.exit_code, EXIT_FAIL)
        self.assertEqual(report.overall, "FAIL")
        self.assertTrue(any(c.name == "snapshot_evidence" and c.status == "FAIL"
                            for c in report.checks))

    def test_exported_hash_disagreeing_with_present_checkpoint_hash_fails(self):
        identity = raw_identity()
        identity["checkpointDeviceIdentifierHash"] = _band_identity_hash(
            RAW_BAND_ID, BAND_IDENTITY_HASH_PREFIX)
        identity["bandIdHash"] = _band_identity_hash(RAW_BAND_ID_B,
                                                     BAND_IDENTITY_HASH_PREFIX)
        a = self._snap("a", exported_identity(RAW_BAND_ID))
        b = self._snap("b", identity)
        self.assertEqual(self._exit(a, b), EXIT_FAIL)

    def test_checkpoint_hash_disagreeing_with_checkpoint_identifier_fails(self):
        identity = raw_identity(checkpointDeviceIdentifierHash=_band_identity_hash(
            RAW_BAND_ID_B, BAND_IDENTITY_HASH_PREFIX))
        a = self._snap("a", exported_identity(RAW_BAND_ID))
        b = self._snap("b", identity)  # checkpoint row names band A
        self.assertEqual(self._exit(a, b), EXIT_FAIL)

    # -- Exact hash form: prefix plus lowercase 64-character hex digest -- #
    def test_malformed_exported_hash_fails_next_to_checkpoint_evidence(self):
        valid = _band_identity_hash(RAW_BAND_ID, BAND_IDENTITY_HASH_PREFIX)
        cases = {
            "wrong prefix": {"hashPrefix": "strap.band.identity.v2:"},
            "uppercase prefix": {"hashPrefix": "STRAP.BAND.IDENTITY.V1:"},
            "uppercase digest": {"bandIdHash": valid.upper()},
            "wrong length": {"bandIdHash": valid[:-1]},
            "bare digest without prefix": {"hashPrefix": "", "bandIdHash": valid},
            "trailing whitespace": {"bandIdHash": valid + " "},
            "prefixed digest": {"bandIdHash": BAND_IDENTITY_HASH_PREFIX + valid},
        }
        a = self._snap("a", exported_identity(RAW_BAND_ID))
        for index, (label, overrides) in enumerate(cases.items()):
            bad = raw_identity(**overrides)
            bad.pop("checkpointDeviceIdentifierHash")
            b = self._snap("bad-%d" % index, bad)
            self.assertEqual(self._exit(a, b), EXIT_FAIL, msg=label)

    def test_malformed_exported_hash_alone_is_inconclusive(self):
        # No checkpoint row: the malformed hash is the only evidence, so it
        # must stay INCONCLUSIVE (missing evidence), never PASS or FAIL.
        bad = raw_identity(bandIdHash="not-a-hash")
        bad.pop("checkpointDeviceIdentifierHash")
        a = self._snap("a", exported_identity(RAW_BAND_ID))
        b = self._snap("b", bad, device_id=None)
        report = verify(str(a), str(b))
        self.assertEqual(report.exit_code, EXIT_INCONCLUSIVE)
        self.assertEqual(report.overall, "INCONCLUSIVE")

    def test_exact_prefix_lowercase_hex_is_accepted(self):
        snap = self._snap("a", exported_identity(RAW_BAND_ID))
        identity = json.loads((snap / "manifest.json").read_text())["deviceIdentity"]
        self.assertEqual(identity["hashPrefix"], BAND_IDENTITY_HASH_PREFIX)
        self.assertEqual(len(identity["bandIdHash"]), 64)
        self.assertEqual(identity["bandIdHash"], identity["bandIdHash"].lower())
        b = self._snap("b", exported_identity(RAW_BAND_ID), build="b2")
        self.assertEqual(self._exit(snap, b), EXIT_PASS)

    def test_malformed_exported_identity_never_passes(self):
        a = self._snap("a", exported_identity(RAW_BAND_ID))
        cases = [
            {"version": 1, "algorithm": "md5", "hashPrefix": BAND_IDENTITY_HASH_PREFIX},
            {"version": 99, "algorithm": "sha256", "hashPrefix": BAND_IDENTITY_HASH_PREFIX},
            {"version": 1, "algorithm": "sha256", "hashPrefix": BAND_IDENTITY_HASH_PREFIX,
             "bandIdHash": "not-a-hash"},
            "unexpected-string",
        ]
        for index, bad in enumerate(cases):
            b = self._snap("bad-%d" % index, bad)
            self.assertNotEqual(self._exit(a, b), EXIT_PASS, msg=str(bad))


if __name__ == "__main__":
    unittest.main()
