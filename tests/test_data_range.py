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


class TestDataRangeRevisionHardening(unittest.TestCase):
    @staticmethod
    def _body(rev: int, used: int, wr: int, clock: bool = True) -> bytes:
        return struct.pack(
            "<B16I",
            rev,
            1,
            4,
            wr,
            4,
            0,
            100,
            used,
            15 * (100 - (wr - 4)),
            1797000000 if clock else 0,
            0,
            1797000200 if clock else 0,
            0,
            1797000200 if clock else 0,
            0,
            1797001000 if clock else 0,
            0,
        )

    @classmethod
    def _fallback(cls, payload: DataRangeResponse):
        from whoop.fallback_dating import DataRangeFallbackDater

        dater = DataRangeFallbackDater()
        dater.set_data_range(payload)
        for _ in range(3):
            dater.note_rtc_failure()
        return dater

    def test_unsupported_revision_diagnostic_only(self):
        for rev in (0, 2, 255):
            for used, wr in ((0, 4), (30, 6)):
                with self.subTest(rev=rev, used=used):
                    p = decode_data_range_response(self._body(rev, used, wr))
                    self.assertIsNotNone(p)
                    assert p is not None
                    self.assertEqual(p.revision, rev)
                    self.assertFalse(p.is_valid_revision)
                    self.assertTrue(p.has_valid_ring_geometry)
                    self.assertFalse(p.has_usable_range)
                    self.assertIsNone(p.validated_pages_behind)
                    self.assertFalse(p.has_zero_backlog)
                    self.assertFalse(p.has_backlog)
                    self.assertFalse(p.is_empty)
                    self.assertFalse(p.has_clock_anchor)
                    fb = self._fallback(p)
                    self.assertFalse(fb.is_fallback_dating_enabled)
                    self.assertIsNone(fb.date_record(0, 1, 0, 3))

    def test_supported_valid_backlog_and_empty_and_disarm_on_revocation(self):
        p_backlog = decode_data_range_response(self._body(1, 30, 6))
        assert p_backlog is not None
        self.assertTrue(p_backlog.has_usable_range)
        self.assertTrue(p_backlog.has_backlog)
        self.assertEqual(p_backlog.validated_pages_behind, 2)
        self.assertTrue(p_backlog.has_clock_anchor)
        self.assertEqual(self._fallback(p_backlog).date_record(0, 1, 0, 3), 1797000500)

        p_empty = decode_data_range_response(self._body(1, 0, 4))
        assert p_empty is not None
        self.assertTrue(p_empty.has_zero_backlog)
        self.assertTrue(p_empty.is_empty)
        self.assertFalse(self._fallback(p_empty).is_fallback_dating_enabled)

        p_zero_fail = decode_data_range_response(bytes([1]) + bytes(64))
        assert p_zero_fail is not None
        self.assertTrue(p_zero_fail.is_all_zero_failure)
        self.assertFalse(p_zero_fail.is_empty)
        self.assertFalse(p_zero_fail.has_backlog)

        p_noclk = decode_data_range_response(self._body(1, 30, 6, False))
        assert p_noclk is not None
        self.assertTrue(p_noclk.has_backlog)
        self.assertTrue(p_noclk.is_empty)
        self.assertFalse(p_noclk.has_clock_anchor)
        self.assertIsNone(self._fallback(p_noclk).date_record(0, 1, 0, 3))

        fb = self._fallback(decode_data_range_response(self._body(1, 30, 6)))
        self.assertTrue(fb.is_fallback_dating_enabled)
        fb.set_data_range(decode_data_range_response(self._body(2, 30, 6)))
        self.assertFalse(fb.is_fallback_dating_enabled)
        self.assertIsNone(fb.date_record(0, 1, 0, 3))

    def test_ring_wrap_backlog_and_trailing_bytes_decode_safely(self):
        # Wrap-around: trim_page=90, write_page=5, total_pages=100 => 15 pages behind
        wrapped = decode_data_range_response(
            struct.pack(
                "<B16I",
                1, 1, 90, 5, 90, 1, 100, 40, 15 * (100 - 15),
                1797000000, 0, 1797000200, 0, 1797000200, 0, 1797001000, 0,
            ) + b"\x00\x00\xFF\xFF"
        )
        assert wrapped is not None
        self.assertTrue(wrapped.has_usable_range)
        self.assertEqual(wrapped.validated_pages_behind, 15)
        self.assertTrue(wrapped.has_consistent_free_records)


if __name__ == "__main__":
    unittest.main()
