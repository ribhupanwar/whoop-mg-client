"""Deterministic unit tests for DataRangeFallbackDater."""

import unittest
from whoop.data_range import DataRangeResponse
from whoop.fallback_dating import DataRangeFallbackDater


def make_data_range(
    oldest_unix: int,
    newest_unix: int,
    total_pages: int = 1000,
    write_page: int = 100,
    trim_page: int = 80,
    used_records: int = 200,
) -> DataRangeResponse:
    return DataRangeResponse(
        revision=1,
        raw_old_page=80 if total_pages > 80 else 0,
        read_page=80 if total_pages > 80 else 0,
        write_page=write_page,
        trim_page=trim_page,
        wrap_count=0,
        total_pages=total_pages,
        used_records=used_records,
        free_records=800,
        oldest_unix=oldest_unix,
        trim_unix=oldest_unix,
        current_read_unix=oldest_unix,
        newest_unix=newest_unix,
    )


class TestDataRangeFallbackDater(unittest.TestCase):
    def setUp(self) -> None:
        self.dater = DataRangeFallbackDater(max_retries=3)
        self.valid_range = make_data_range(
            oldest_unix=1_700_000_000,
            newest_unix=1_700_003_600,  # 1 hour span
        )

    def test_plausible_timestamp_never_modified(self) -> None:
        ts = 1_700_001_234
        dated = self.dater.date_record(sample_unix=ts, record_index=0)
        self.assertEqual(dated, ts)
        self.assertEqual(self.dater.records_dated_count, 0)

    def test_unanchored_timestamp_dropped_when_disabled(self) -> None:
        dated = self.dater.date_record(sample_unix=0, record_index=0)
        self.assertIsNone(dated)
        self.assertFalse(self.dater.is_fallback_dating_enabled)

    def test_fallback_dating_engaged_after_three_rtc_failures(self) -> None:
        self.dater.set_data_range(self.valid_range)
        self.assertFalse(self.dater.note_rtc_failure())
        self.assertFalse(self.dater.note_rtc_failure())
        self.assertTrue(self.dater.note_rtc_failure())
        self.assertTrue(self.dater.is_fallback_dating_enabled)

        # Batch of 5 unanchored records spanning the 3600s range
        dated_0 = self.dater.date_record(sample_unix=0, record_index=0, first_index_in_batch=0, total_records_in_batch=5)
        dated_2 = self.dater.date_record(sample_unix=0, record_index=2, first_index_in_batch=0, total_records_in_batch=5)
        dated_4 = self.dater.date_record(sample_unix=0, record_index=4, first_index_in_batch=0, total_records_in_batch=5)

        self.assertEqual(dated_0, 1_700_000_000)
        self.assertEqual(dated_2, 1_700_001_800)
        self.assertEqual(dated_4, 1_700_003_600)
        self.assertEqual(self.dater.records_dated_count, 3)

    def test_rtc_synchronization_disables_fallback_dating(self) -> None:
        self.dater.set_data_range(self.valid_range)
        for _ in range(3):
            self.dater.note_rtc_failure()
        self.assertTrue(self.dater.is_fallback_dating_enabled)

        # Successful sync
        self.dater.note_rtc_synchronized()
        self.assertFalse(self.dater.is_fallback_dating_enabled)
        self.assertEqual(self.dater.rtc_sync_failures, 0)

        # Now unanchored records are dropped again
        self.assertIsNone(self.dater.date_record(sample_unix=0, record_index=0))

    def test_invalid_range_span_rejected(self) -> None:
        # Range with negative span (newest < oldest)
        invalid_range = make_data_range(
            oldest_unix=1_700_000_000,
            newest_unix=1_700_000_000 - 100,  # backwards
        )
        self.dater.set_data_range(invalid_range)
        for _ in range(3):
            self.dater.note_rtc_failure()
        self.assertFalse(self.dater.is_fallback_dating_enabled)
        self.assertIsNone(self.dater.date_record(sample_unix=0, record_index=0))

    def test_invalid_ring_geometry_or_zero_backlog_rejected_for_fallback_dating(self) -> None:
        bad_geom = make_data_range(
            oldest_unix=1_700_000_000,
            newest_unix=1_700_003_600,
            total_pages=100,
            write_page=150,
            trim_page=90,
            used_records=200,
        )
        self.dater.set_data_range(bad_geom)
        for _ in range(3):
            self.dater.note_rtc_failure()
        self.assertFalse(self.dater.is_fallback_dating_enabled)

        zero_backlog = make_data_range(
            oldest_unix=1_700_000_000,
            newest_unix=1_700_003_600,
            total_pages=1000,
            write_page=100,
            trim_page=100,
            used_records=0,
        )
        self.dater.set_data_range(zero_backlog)
        self.assertFalse(self.dater.is_fallback_dating_enabled)


if __name__ == "__main__":
    unittest.main()
