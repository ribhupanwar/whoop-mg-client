import unittest

from whoop.data_range import DataRangeResponse
from whoop.history_integrity import RangeVerdict, assess_overwrite

T0 = 1_780_000_000


def _range(oldest=T0, newest=T0 + 3600, wrap=0):
    return DataRangeResponse(
        revision=1, raw_old_page=0, read_page=0, write_page=10, trim_page=0,
        wrap_count=wrap, total_pages=100, used_records=10, free_records=90,
        oldest_unix=oldest, trim_unix=None, current_read_unix=None, newest_unix=newest,
    )


class AssessOverwriteTests(unittest.TestCase):
    def test_missing_range_gives_no_verdict(self):
        self.assertIs(assess_overwrite(None, T0).verdict, RangeVerdict.NO_RANGE)
        self.assertIs(assess_overwrite(_range(oldest=None), T0).verdict, RangeVerdict.NO_RANGE)

    def test_implausible_clock_never_claims_overwrite(self):
        out = assess_overwrite(_range(oldest=0, newest=5), T0)
        self.assertIs(out.verdict, RangeVerdict.CLOCK_IMPLAUSIBLE)
        self.assertIsNone(out.missing_start_unix)

    def test_newest_before_oldest_is_inconsistent(self):
        self.assertIs(assess_overwrite(_range(oldest=T0 + 10, newest=T0), T0).verdict,
                      RangeVerdict.INCONSISTENT)

    def test_no_host_frontier_is_reported_not_guessed(self):
        self.assertIs(assess_overwrite(_range(), None).verdict, RangeVerdict.NO_HOST_FRONTIER)

    def test_overlapping_range_is_contiguous(self):
        self.assertIs(assess_overwrite(_range(oldest=T0), T0 + 100).verdict, RangeVerdict.CONTIGUOUS)

    def test_gap_within_tolerance_is_contiguous(self):
        out = assess_overwrite(_range(oldest=T0 + 300), T0, tolerance_s=300)
        self.assertIs(out.verdict, RangeVerdict.CONTIGUOUS)

    def test_gap_beyond_tolerance_is_probable_overwrite_with_interval(self):
        out = assess_overwrite(_range(oldest=T0 + 301), T0, tolerance_s=300)
        self.assertIs(out.verdict, RangeVerdict.PROBABLE_OVERWRITE)
        self.assertEqual((out.missing_start_unix, out.missing_end_unix), (T0, T0 + 301))

    def test_wrap_advance_is_reported_independently_of_verdict(self):
        out = assess_overwrite(_range(wrap=5), T0 + 100, previous_wrap_count=4)
        self.assertTrue(out.wrap_advanced)
        self.assertIs(out.verdict, RangeVerdict.CONTIGUOUS)

    def test_no_previous_wrap_count_means_no_wrap_signal(self):
        self.assertFalse(assess_overwrite(_range(wrap=9), T0).wrap_advanced)


if __name__ == "__main__":
    unittest.main()
