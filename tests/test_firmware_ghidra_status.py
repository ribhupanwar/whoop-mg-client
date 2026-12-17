"""Firmware query framing regression, based on the observed V1.4.0 log."""
import unittest

from tools.firmware_ghidra_status import MAX_LOG_BYTES, parse_status

SHA = "74b52a33fa138c1b17a426137f1f21648a83d8d35ddfb00398872327ad8d1e80"
RECORDS = [
    f"SHA256={SHA}",
    "language=ARM:LE:32:Cortex",
    "imageBase=00000000",
    "functions=1828",
    "block=ram 00000000..001a792f",
    "END",
]
LOG = "\n".join(
    ["INFO  REPORT: Execute script: StrapFirmwareQuery.java 'status' '0'  (HeadlessAnalyzer)"]
    + [f"INFO  StrapFirmwareQuery.java> STRAP_FW|{record} (GhidraScript)  " for record in RECORDS]
    + ["SLF4J(W): No SLF4J providers were found."]
)


class FirmwareGhidraStatusTests(unittest.TestCase):
    def parse(self, log=LOG, returncode=0, sha=SHA):
        return parse_status(log, returncode=returncode, expected_sha256=sha)

    def test_observed_headless_prefix_and_suffix(self):
        result = self.parse()
        self.assertEqual(result["status"], "complete")
        self.assertEqual(result["sha256"], SHA)
        self.assertEqual(result["functions"], 1828)
        self.assertEqual(result["image_base"], 0)
        self.assertEqual(result["memory_blocks"], [
            {"name": "ram", "start": 0, "end": 0x1A792F},
        ])
        for gate in ("runtime_mapping_verified", "manufacturer_authenticity_verified", "installation_authorized"):
            self.assertIs(result[gate], False)

    def test_plain_markers_and_windows_line_endings(self):
        log = "\r\n".join("STRAP_FW|" + record for record in RECORDS)
        self.assertEqual(self.parse(log), self.parse())

    def test_missing_terminal_marker(self):
        with self.assertRaises(ValueError):
            self.parse(LOG.replace("STRAP_FW|END", "STRAP_FW|TRUNCATED"))

    def test_missing_field(self):
        with self.assertRaises(ValueError):
            self.parse("\n".join("STRAP_FW|" + r for r in RECORDS if not r.startswith("language")))

    def test_wrong_hash_and_failed_process(self):
        for kw in ({"sha": "0" * 64}, {"returncode": 1}, {"sha": ""}):
            with self.subTest(kw=kw), self.assertRaises(ValueError):
                self.parse(**kw)

    def test_duplicate_fields_and_extra_frames(self):
        for log in (
            LOG.replace("STRAP_FW|END", "STRAP_FW|functions=1828\nSTRAP_FW|END"),
            LOG + "\n" + LOG,
        ):
            with self.subTest(log=log), self.assertRaises(ValueError):
                self.parse(log)

    def test_malformed_metadata(self):
        for old, new in (
            ("00000000..001a792f", "001a792f..00000000"),
            ("imageBase=00000000", "imageBase=bogus"),
            ("functions=1828", "functions=0"),
            ("ARM:LE:32:Cortex", "AARCH64:LE:64:v8A"),
        ):
            with self.subTest(old=old), self.assertRaises(ValueError):
                self.parse(LOG.replace(old, new))

    def test_overlapping_blocks(self):
        with self.assertRaises(ValueError):
            self.parse(LOG.replace("STRAP_FW|END", "STRAP_FW|block=other 00000010..00000020\nSTRAP_FW|END"))

    def test_oversized_output(self):
        with self.assertRaises(ValueError):
            self.parse(LOG + " " * MAX_LOG_BYTES)

    def test_unrelated_log_cannot_supply_fields(self):
        with self.assertRaises(ValueError):
            self.parse(LOG.replace("STRAP_FW|language", "OTHER|language"))


if __name__ == "__main__":
    unittest.main()
