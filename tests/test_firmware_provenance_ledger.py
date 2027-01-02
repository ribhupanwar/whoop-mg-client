import json
from pathlib import Path
import unittest

from whoop.firmware_provenance import FirmwareProvenanceEntry, FirmwareProvenanceLedger


GOLDEN_PATH = Path(__file__).resolve().parents[1] / "tools" / "research" / "firmware_provenance_golden_fixture.json"


class FirmwareProvenanceLedgerTests(unittest.TestCase):
    def test_late_arrival_gap_preserves_t300_observation(self):
        ledger = FirmwareProvenanceLedger()
        ledger.observe(device_scope="band_a", session_id="s1", observed_unix=100.0, firmware_version="50.43.1.0")
        ledger.observe(device_scope="band_a", session_id="s1", observed_unix=300.0, firmware_version="50.43.1.0")
        ledger.mark_unknown_gap(device_scope="band_a", session_id="s1", observed_unix=200.0)

        self.assertIsNone(ledger.resolve(99.0, device_scope="band_a"))
        self.assertEqual(ledger.resolve(150.0, device_scope="band_a").firmware_version, "50.43.1.0")
        self.assertIsNone(ledger.resolve(250.0, device_scope="band_a"))
        self.assertEqual(ledger.resolve(300.0, device_scope="band_a").firmware_version, "50.43.1.0")
        self.assertEqual(len(ledger.entries), 3)

    def test_same_timestamp_conflict_fails_closed(self):
        ledger = FirmwareProvenanceLedger()
        ledger.observe(device_scope="band_a", session_id="s1", observed_unix=100.0, firmware_version="50.43.1.0")
        ledger.observe(device_scope="band_a", session_id="s1", observed_unix=100.0, firmware_version="50.44.1.0")
        self.assertIsNone(ledger.resolve(100.0, device_scope="band_a"))
        self.assertIsNone(ledger.resolve(150.0, device_scope="band_a"))

    def test_exact_duplicate_suppressed_and_clock_rollback(self):
        ledger = FirmwareProvenanceLedger()
        ledger.observe(device_scope="band_a", session_id="s1", observed_unix=500.0, firmware_version="50.44.1.0")
        ledger.observe(device_scope="band_a", session_id="s1", observed_unix=500.0, firmware_version="50.44.1.0")
        self.assertEqual(len(ledger.entries), 1)
        # Clock rolled back to 400 -> must NOT be attributed to the t=500 observation
        self.assertIsNone(ledger.resolve(400.0, device_scope="band_a"))
        ledger.mark_unknown_gap(device_scope="band_a", session_id="s2", observed_unix=400.0)
        self.assertIsNone(ledger.resolve(450.0, device_scope="band_a"))
        self.assertEqual(ledger.resolve(500.0, device_scope="band_a").firmware_version, "50.44.1.0")

    def test_device_replacement_isolation(self):
        ledger = FirmwareProvenanceLedger()
        ledger.observe(device_scope="band_a", session_id="s1", observed_unix=100.0, firmware_version="50.43.1.0")
        ledger.observe(device_scope="band_b", session_id="s2", observed_unix=150.0, firmware_version="50.44.1.0")
        self.assertEqual(ledger.resolve(200.0, device_scope="band_a").firmware_version, "50.43.1.0")
        self.assertEqual(ledger.resolve(200.0, device_scope="band_b").firmware_version, "50.44.1.0")
        self.assertIsNone(ledger.resolve(120.0, device_scope="band_b"))

    def test_late_historical_import_and_session_expiration(self):
        ledger = FirmwareProvenanceLedger()
        ledger.observe(
            device_scope="band_a",
            session_id="s1",
            observed_unix=1000.0,
            acquisition_unix=50.0,
            firmware_version="50.44.1.0",
            session_expires_unix=1500.0,
        )
        # Historical sample acquired at t=50 before first observation at t=1000
        self.assertIsNone(ledger.resolve(50.0, device_scope="band_a"))
        self.assertEqual(ledger.resolve(1200.0, device_scope="band_a").firmware_version, "50.44.1.0")
        # Expired session
        self.assertIsNone(ledger.resolve(1501.0, device_scope="band_a"))

    def test_shared_golden_fixture_round_trip(self):
        raw = json.loads(GOLDEN_PATH.read_text(encoding="utf-8"))
        ledger = FirmwareProvenanceLedger.from_dict(raw)
        self.assertEqual(ledger.to_dict(), raw)
        self.assertIsNone(ledger.resolve(99.0, device_scope="band_a"))
        self.assertEqual(ledger.resolve(150.0, device_scope="band_a").firmware_version, "50.43.1.0")
        self.assertIsNone(ledger.resolve(250.0, device_scope="band_a"))
        self.assertEqual(ledger.resolve(300.0, device_scope="band_a").firmware_version, "50.43.1.0")
        self.assertEqual(ledger.resolve(300.0, device_scope="band_a").acquisition_unix, 295.0)
        self.assertEqual(ledger.resolve(200.0, device_scope="band_b").firmware_version, "50.44.1.0")

    def test_invalid_schema_and_entries_rejected(self):
        with self.assertRaises(ValueError):
            FirmwareProvenanceLedger.from_dict({"schema": "firmware_provenance_ledger/v1", "retroactive_guessing": False, "entries": []})
        with self.assertRaises(ValueError):
            FirmwareProvenanceLedger.from_dict({"schema": "firmware_provenance_ledger/v2", "retroactive_guessing": True, "entries": []})
        with self.assertRaises(ValueError):
            FirmwareProvenanceEntry(device_scope="band_a", session_id="s1", observed_unix=-1.0, source="client_hello", firmware_version="50.44.1.0")
        with self.assertRaises(ValueError):
            FirmwareProvenanceEntry(device_scope="band_a", session_id="s1", observed_unix=10.0, source="unknown_gap", firmware_version="50.44.1.0")
        with self.assertRaises(ValueError):
            FirmwareProvenanceEntry(device_scope="band_a", session_id="s1", observed_unix=10.0, source="client_hello", firmware_version="50.44.1.0", session_expires_unix=9.0)


if __name__ == "__main__":
    unittest.main()
