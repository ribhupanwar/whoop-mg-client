"""Regression fixtures from the observed V1.4.0 Ghidra refs query."""
import unittest

from tools.firmware_ghidra_refs import parse_references

SHA = "74b52a33fa138c1b17a426137f1f21648a83d8d35ddfb00398872327ad8d1e80"
RECORDS = [
    f"SHA256={SHA}",
    "to=0004a4ec from=0004a646 type=UNCONDITIONAL_CALL function=0004a5c4",
    "to=0004a4ec from=00024a30 type=UNCONDITIONAL_CALL function=none",
    "END",
]


def frame(records):
    return "\n".join(f"INFO  StrapFirmwareQuery.java> STRAP_FW|{r} (GhidraScript)  " for r in records)


class FirmwareGhidraReferenceTests(unittest.TestCase):
    def parse(self, records=RECORDS, **kwargs):
        args = {"returncode": 0, "expected_sha256": SHA, "queried_address": 0x4A4EC}
        args.update(kwargs)
        return parse_references(frame(records), **args)

    def test_observed_logged_references(self):
        result = self.parse()
        self.assertEqual(result["status"], "complete")
        self.assertEqual(result["references"], [
            {"to": 0x4A4EC, "from": 0x4A646, "type": "UNCONDITIONAL_CALL", "function": 0x4A5C4},
            {"to": 0x4A4EC, "from": 0x24A30, "type": "UNCONDITIONAL_CALL", "function": None},
        ])
        self.assertEqual(result["address_space"], "ghidra_import")
        self.assertFalse(result["runtime_mapping_verified"])
        self.assertFalse(result["manufacturer_authenticity_verified"])
        self.assertFalse(result["installation_authorized"])

    def test_empty_complete_frame(self):
        self.assertEqual(self.parse([RECORDS[0], "END"])["references"], [])

    def test_truncated_and_duplicate_frames(self):
        for records in (RECORDS[:-1], RECORDS[1:], RECORDS + RECORDS, RECORDS[:2] + RECORDS[1:]):
            with self.subTest(records=records), self.assertRaises(ValueError):
                self.parse(records)

    def test_wrong_hash_and_failed_process(self):
        for args in ({"expected_sha256": "0" * 64}, {"returncode": 1}):
            with self.subTest(args=args), self.assertRaises(ValueError):
                self.parse(**args)

    def test_unrelated_query_or_malformed_ref(self):
        with self.assertRaises(ValueError):
            self.parse(queried_address=0x100)
        with self.assertRaises(ValueError):
            self.parse([RECORDS[0], "to=0004a4ec from=oops type=DATA function=none", "END"])


if __name__ == "__main__":
    unittest.main()
