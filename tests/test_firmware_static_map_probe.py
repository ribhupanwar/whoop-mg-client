"""Synthetic regressions for the read-only firmware map evidence scanner."""
import struct
import tempfile
import unittest
from pathlib import Path

from tools.firmware_static_map_probe import (
    IMAGE_SIZE, LOG_POINTERS, MONTH_TABLE, MONTH_TABLE_POINTER,
    Q15_CENTISECOND_GRID, VECTOR_OFFSET, analyze_mapping,
    read_pinned_image, timestamp_grid_status,
)


class FirmwareStaticMapProbeTests(unittest.TestCase):
    @staticmethod
    def fixture(delta=0x20000):
        data = bytearray(IMAGE_SIZE)
        table = MONTH_TABLE_POINTER - delta
        data[table:table + len(MONTH_TABLE)] = MONTH_TABLE
        for pointer in LOG_POINTERS:
            off = pointer - delta
            data[off:off + 4] = b"log\0"
        struct.pack_into("<16I", data, VECTOR_OFFSET,
                         0x10009C40, delta + 0x4001, *([0] * 14))
        data[0x4000:0x4010] = bytes(range(1, 17))
        label = b"SLEEPFLAG: synthetic\0"
        data[0x8000:0x8000 + len(label)] = label
        struct.pack_into("<I", data, 0x9000, delta + 0x8000)
        return data

    def test_static_candidate_preserves_nonverification(self):
        result = analyze_mapping(bytes(self.fixture()))
        self.assertEqual(result["status"], "candidate_mappings")
        self.assertEqual(len(result["candidates"]), 1)
        candidate = result["candidates"][0]
        self.assertEqual(candidate["candidate_runtime_minus_file"], 0x20000)
        self.assertEqual(candidate["printable_log_pointer_count"], len(LOG_POINTERS))
        self.assertEqual(candidate["vectors"][0]["candidate_file_offset"], "0x4000")
        self.assertTrue(candidate["vectors"][0]["thumb_bit_set"])
        self.assertIn("0x9000", candidate["sensor_string_references"][0]["aligned_literal_candidates"])
        for key in ("runtime_mapping_verified", "manufacturer_authenticity_verified",
                    "installation_authorized"):
            self.assertFalse(result[key])

    def test_missing_and_ambiguous_calendar_anchors(self):
        result = analyze_mapping(bytes(IMAGE_SIZE))
        self.assertEqual(result["status"], "no_calendar_anchor")
        self.assertEqual(result["candidates"], [])
        data = self.fixture()
        data[0x5000:0x5000 + len(MONTH_TABLE)] = MONTH_TABLE
        result = analyze_mapping(bytes(data))
        self.assertEqual(len(result["candidates"]), 2)
        self.assertEqual(result["candidates"][0]["candidate_runtime_minus_file"], 0x20000)
        self.assertFalse(result["runtime_mapping_verified"])

    def test_wrong_size_and_digest_rejected(self):
        with tempfile.TemporaryDirectory() as tmp:
            image = Path(tmp) / "test.bin"
            image.write_bytes(b"wrong")
            with self.assertRaisesRegex(ValueError, "size mismatch"):
                read_pinned_image(image)
            image.write_bytes(bytes(IMAGE_SIZE))
            with self.assertRaisesRegex(ValueError, "digest mismatch"):
                read_pinned_image(image)

    def test_timestamp_grid_is_diagnostic_not_a_rejection_policy(self):
        self.assertEqual(len(Q15_CENTISECOND_GRID), 100)
        self.assertEqual(timestamp_grid_status(0), "centisecond_grid")
        self.assertEqual(timestamp_grid_status(327), "centisecond_grid")
        self.assertEqual(timestamp_grid_status(32440), "centisecond_grid")
        self.assertEqual(timestamp_grid_status(1), "off_grid")
        self.assertEqual(timestamp_grid_status(32767), "off_grid")
        self.assertEqual(timestamp_grid_status(32768), "invalid_q15")
        self.assertEqual(timestamp_grid_status(-1), "invalid_q15")
        self.assertEqual(timestamp_grid_status(True), "invalid_q15")


if __name__ == "__main__":
    unittest.main()
