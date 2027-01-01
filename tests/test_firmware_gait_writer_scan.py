"""Synthetic encoding checks only; no BLE or firmware installation."""
import tempfile
import unittest
from pathlib import Path

from tools.firmware_gait_writer_scan import audit, scan_candidates


class FirmwareGaitWriterScanTests(unittest.TestCase):
    def test_known_serializer_encoding_and_nearby_alias(self):
        data = bytes.fromhex("07f58052"  # add.w r2, r7, #0x1000
                             "002b"      # cmp r3, #0
                             "92f8156a")  # ldrb.w r6, [r2,#0xa15]
        report = scan_candidates(data)
        self.assertEqual(report["class_store_candidates"]["total"], 0)
        row = report["tuple_load_candidates"]["candidates"][0]
        self.assertEqual(row["file_offset"], "0x6")
        self.assertEqual(row["displacement"], "0xa15")
        self.assertTrue(row["covers_class_byte"])
        self.assertEqual(row["nearby_add_1000_file_offset"], "0x0")
        self.assertEqual(row["nearby_add_source_register"], 7)

    def test_byte_and_wider_stores_covering_class_are_counted(self):
        data = bytes.fromhex("82f8156a"  # strb.w r6,[r2,#0xa15]
                             "a2f8141a"  # strh.w r1,[r2,#0xa14]
                             "c2f8121a"  # str.w r1,[r2,#0xa12]
                             "a2f8121a"  # strh.w r1,[r2,#0xa12]
                             "82f8176a")  # outside tuple
        report = scan_candidates(data)
        self.assertEqual(report["class_store_candidates"]["total"], 3)
        self.assertEqual(report["tuple_store_candidates"]["total"], 1)
        self.assertEqual([x["op"] for x in report["class_store_candidates"]["candidates"]],
                         ["strb", "strh", "str"])
        self.assertTrue(all(x["covers_class_byte"]
                            for x in report["class_store_candidates"]["candidates"]))

    def test_literal_load_references_exact_pointer_slot(self):
        # 16-bit LDR r7,[pc,#4] at 0 targets file offset 8.
        data = bytes.fromhex("014f0000000000003c210910")
        report = scan_candidates(data)
        self.assertEqual(report["context_pointer_literals"]["total"], 1)
        self.assertEqual(report["context_pointer_loads"]["total"], 1)
        self.assertEqual(report["context_pointer_loads"]["candidates"][0]["literal_file_offset"], "0x8")

    def test_wrong_image_fails_closed(self):
        with tempfile.TemporaryDirectory() as temp:
            image = Path(temp) / "wrong.bin"
            image.write_bytes(b"not reference")
            with self.assertRaisesRegex(ValueError, "Not the pinned"):
                audit(image)

    def test_report_cap_preserves_total_and_truncation(self):
        report = scan_candidates(bytes.fromhex("82f8156a") * 260)
        group = report["class_store_candidates"]
        self.assertEqual(group["total"], 260)
        self.assertEqual(len(group["candidates"]), 256)
        self.assertTrue(group["truncated"])


if __name__ == "__main__":
    unittest.main()
