import unittest

from whoop.firmware_provenance import FirmwareProvenanceEntry, FirmwareProvenanceLedger


class FirmwareProvenanceLedgerTests(unittest.TestCase):
    def test_never_retroactively_attributes_earlier_timestamps(self):
        ledger = FirmwareProvenanceLedger()
        ledger.observe(observed_unix=1000.0, firmware_version="50.44.1.0", sigproc_version="50.42.1.0")
        self.assertIsNone(ledger.resolve(999.9))
        hit = ledger.resolve(1000.0)
        self.assertIsNotNone(hit)
        self.assertEqual(hit.firmware_version, "50.44.1.0")
        self.assertEqual(hit.sigproc_version, "50.42.1.0")

    def test_unknown_gap_blocks_carry_forward_and_round_trips(self):
        ledger = FirmwareProvenanceLedger()
        ledger.observe(observed_unix=100.0, firmware_version="50.43.1.0", source="client_hello")
        ledger.observe(observed_unix=120.0, firmware_version="50.43.1.0", source="client_hello")
        self.assertEqual(len(ledger.entries), 1)  # collapsed duplicate
        ledger.mark_unknown_gap(observed_unix=200.0)
        ledger.observe(observed_unix=300.0, firmware_version="50.44.1.0", source="boot_device_info")

        self.assertEqual(ledger.resolve(150.0).firmware_version, "50.43.1.0")
        self.assertIsNone(ledger.resolve(250.0))
        self.assertEqual(ledger.resolve(300.0).firmware_version, "50.44.1.0")

        payload = ledger.to_dict()
        self.assertFalse(payload["retroactive_guessing"])
        restored = FirmwareProvenanceLedger.from_dict(payload)
        self.assertEqual(restored.resolve(150.0).firmware_version, "50.43.1.0")
        self.assertIsNone(restored.resolve(250.0))
        self.assertEqual(restored.resolve(300.0).firmware_version, "50.44.1.0")

    def test_validation_rejects_bad_inputs(self):
        with self.assertRaises(ValueError):
            FirmwareProvenanceEntry(observed_unix=-1.0, firmware_version="50.44.1.0", sigproc_version=None, source="client_hello")
        with self.assertRaises(ValueError):
            FirmwareProvenanceEntry(observed_unix=10.0, firmware_version="   ", sigproc_version=None, source="client_hello")
        with self.assertRaises(ValueError):
            FirmwareProvenanceEntry(observed_unix=10.0, firmware_version="50.44.1.0", sigproc_version=None, source="guessed")
        with self.assertRaises(ValueError):
            FirmwareProvenanceLedger.from_dict({"schema": "wrong/v0", "entries": []})


if __name__ == "__main__":
    unittest.main()
