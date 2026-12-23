import struct
import unittest

from whoop.data_range import (
    DataRangeCrcGate,
    DataRangeResponse,
    decode_data_range_response,
)


class TestDataRangeResponse(unittest.TestCase):
    def _make_payload(
        self,
        rev=1,
        raw_old=10,
        read_p=20,
        write_p=130,
        trim_p=100,
        wrap_c=0,
        total_p=131072,
        used_rec=5000,
        free_rec=80000,
        oldest_s=1780000000,
        trim_s=1781000000,
        read_s=1782000000,
        newest_s=1786000000,
    ) -> bytes:
        return struct.pack(
            "<B8I8I",
            rev,
            raw_old,
            read_p,
            write_p,
            trim_p,
            wrap_c,
            total_p,
            used_rec,
            free_rec,
            oldest_s,
            0,
            trim_s,
            0,
            read_s,
            0,
            newest_s,
            0,
        )

    def test_decode_valid_payload(self):
        payload = self._make_payload()
        res = decode_data_range_response(payload)
        self.assertIsNotNone(res)
        self.assertEqual(res.revision, 1)
        self.assertEqual(res.write_page, 130)
        self.assertEqual(res.trim_page, 100)
        self.assertEqual(res.pages_behind, 30)
        self.assertEqual(res.oldest_unix, 1780000000)
        self.assertEqual(res.newest_unix, 1786000000)
        self.assertFalse(res.is_empty)

    def test_pages_behind_ring_wrap(self):
        payload = self._make_payload(write_p=5, trim_p=131070, total_p=131072)
        res = decode_data_range_response(payload)
        self.assertIsNotNone(res)
        self.assertEqual(res.pages_behind, 7)

    def test_truncated_payload_returns_none(self):
        self.assertIsNone(decode_data_range_response(b"short"))

    def test_sentinel_newest_returns_none_for_unix(self):
        payload = self._make_payload(newest_s=0xFFFFFFFF)
        res = decode_data_range_response(payload)
        self.assertIsNotNone(res)
        self.assertIsNone(res.newest_unix)
        self.assertFalse(res.has_clock_anchor)
        self.assertTrue(res.has_valid_ring_geometry)
        self.assertTrue(res.has_backlog)
        self.assertFalse(res.has_zero_backlog)
        self.assertTrue(res.is_empty)

    def test_invalid_ring_geometry_never_negative_or_zero_backlog(self):
        # trim_p >= total_p previously computed negative pages_behind
        bad_trim = decode_data_range_response(
            self._make_payload(write_p=10, trim_p=150, total_p=100, used_rec=500, newest_s=1786000000)
        )
        self.assertIsNotNone(bad_trim)
        self.assertFalse(bad_trim.has_valid_ring_geometry)
        self.assertIsNone(bad_trim.validated_pages_behind)
        self.assertEqual(bad_trim.pages_behind, 0)
        self.assertFalse(bad_trim.has_zero_backlog)
        self.assertFalse(bad_trim.is_empty)

        # write_p >= total_p previously overflowed past total_pages
        bad_write = decode_data_range_response(
            self._make_payload(write_p=250, trim_p=10, total_p=100, used_rec=500, newest_s=0xFFFFFFFF)
        )
        self.assertFalse(bad_write.has_valid_ring_geometry)
        self.assertIsNone(bad_write.validated_pages_behind)
        self.assertEqual(bad_write.pages_behind, 0)
        self.assertFalse(bad_write.is_empty)

        # total_pages == 0 is invalid ring geometry
        zero_total = decode_data_range_response(
            self._make_payload(write_p=5, trim_p=1, total_p=0, used_rec=100)
        )
        self.assertFalse(zero_total.has_valid_ring_geometry)
        self.assertFalse(zero_total.has_zero_backlog)
        self.assertFalse(zero_total.is_empty)

    def test_partial_page_or_full_wrap_with_used_records_is_not_zero_backlog(self):
        res = decode_data_range_response(
            self._make_payload(write_p=100, trim_p=100, total_p=131072, used_rec=42, newest_s=1786000000)
        )
        self.assertTrue(res.has_valid_ring_geometry)
        self.assertEqual(res.pages_behind, 0)
        self.assertFalse(res.has_zero_backlog)
        self.assertTrue(res.has_backlog)
        self.assertFalse(res.is_empty)

        truly_empty = decode_data_range_response(
            self._make_payload(write_p=100, trim_p=100, total_p=131072, used_rec=0, newest_s=1786000000)
        )
        self.assertTrue(truly_empty.has_valid_ring_geometry)
        self.assertTrue(truly_empty.has_zero_backlog)
        self.assertFalse(truly_empty.has_backlog)
        self.assertTrue(truly_empty.is_empty)


class TestDataRangeCrcGate(unittest.TestCase):
    def test_matching_crc_is_valid_and_active(self):
        import zlib
        body = b"A" * 65
        expected_crc = zlib.crc32(body) & 0xFFFFFFFF
        gate = DataRangeCrcGate(max_consecutive_failures=3)

        is_valid, is_stood_down = gate.validate(body, expected_crc)
        self.assertTrue(is_valid)
        self.assertFalse(is_stood_down)
        self.assertEqual(gate.consecutive_failures, 0)

    def test_mismatched_crc_fails_before_threshold(self):
        body = b"A" * 65
        wrong_crc = 0x12345678
        gate = DataRangeCrcGate(max_consecutive_failures=3)

        # Attempt 1
        is_valid, is_stood_down = gate.validate(body, wrong_crc)
        self.assertFalse(is_valid)
        self.assertFalse(is_stood_down)
        self.assertEqual(gate.consecutive_failures, 1)

        # Attempt 2
        is_valid, is_stood_down = gate.validate(body, wrong_crc)
        self.assertFalse(is_valid)
        self.assertFalse(is_stood_down)
        self.assertEqual(gate.consecutive_failures, 2)

    def test_crc_gate_stands_down_after_three_consecutive_failures(self):
        # Sixteen 2.0.11: "Standing the CRC gate down for this connection:
        # a CRC we compute wrongly must not disable the range latch outright."
        body = b"A" * 65
        wrong_crc = 0x12345678
        gate = DataRangeCrcGate(max_consecutive_failures=3)

        gate.validate(body, wrong_crc) # 1
        gate.validate(body, wrong_crc) # 2
        is_valid, is_stood_down = gate.validate(body, wrong_crc) # 3: stands down!

        self.assertTrue(is_valid)
        self.assertTrue(is_stood_down)
        self.assertTrue(gate.is_stood_down)

    def test_matching_crc_resets_failure_count(self):
        import zlib
        body = b"A" * 65
        correct_crc = zlib.crc32(body) & 0xFFFFFFFF
        wrong_crc = 0xDEADBEEF
        gate = DataRangeCrcGate(max_consecutive_failures=3)

        gate.validate(body, wrong_crc)
        self.assertEqual(gate.consecutive_failures, 1)

        is_valid, is_stood_down = gate.validate(body, correct_crc)
        self.assertTrue(is_valid)
        self.assertFalse(is_stood_down)
        self.assertEqual(gate.consecutive_failures, 0)



if __name__ == "__main__":
    unittest.main()
