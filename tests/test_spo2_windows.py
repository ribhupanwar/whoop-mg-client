"""Tests for the nightly SpO2 candidate window aggregation (byte-82 candidate).

These exercise the LeonardSEO-validated median-of-valid-seconds aggregation
(FINDINGS.md sections 13/18) on synthetic second streams. The value stays a
CANDIDATE; these tests never assert clinical accuracy.
"""

import unittest
from dataclasses import replace

from whoop.records import RecordHeader, V18Sample
from whoop.spo2_windows import (
    NightlySpo2Candidate,
    nightly_spo2_candidate,
    spo2_windows,
)


def sample(unix: int, spo2_pct: int | None = None, status: str | None = None) -> V18Sample:
    return V18Sample(
        header=RecordHeader(
            version=18, flags=0x80, record_index=unix, unix=unix, subsec_q15=0
        ),
        heart_rate=58,
        spo2_candidate_raw=spo2_pct,
        spo2_candidate_pct=spo2_pct,
        spo2_candidate_status=status,
    )


def burst(start: int, pcts: list[int]) -> list[V18Sample]:
    """A contiguous one-second burst of in-band candidate percentages."""
    return [sample(start + i, pct, "pct") for i, pct in enumerate(pcts)]


class TestSpo2Windows(unittest.TestCase):
    def test_empty_input_produces_no_value(self):
        result = nightly_spo2_candidate([])
        self.assertIsInstance(result, NightlySpo2Candidate)
        self.assertFalse(result.available)
        self.assertIsNone(result.median_pct)
        self.assertEqual(result.windows, 0)
        self.assertIsNotNone(result.reason)

    def test_single_burst_uses_median_not_mean(self):
        # median([90, 96, 96, 96, 97]) = 96, mean = 95.0
        rows = burst(0, [90, 96, 96, 96, 97])
        windows = spo2_windows(rows)
        self.assertEqual(len(windows), 1)
        self.assertEqual(windows[0].median_pct, 96)
        self.assertEqual(windows[0].valid_seconds, 5)
        result = nightly_spo2_candidate(rows)
        self.assertEqual(result.median_pct, 96.0)
        self.assertEqual(result.windows, 1)

    def test_burst_below_min_valid_seconds_is_dropped(self):
        rows = burst(0, [96, 97, 96, 97])  # only 4 valid seconds
        self.assertEqual(spo2_windows(rows), [])
        result = nightly_spo2_candidate(rows)
        self.assertFalse(result.available)
        self.assertEqual(result.valid_seconds, 0)

    def test_out_of_band_and_status_seconds_are_excluded(self):
        rows = [
            sample(0, 96, "pct"),
            sample(1, 96, "pct"),
            sample(2, 96, "pct"),
            sample(3, 96, "pct"),
            sample(4, 96, "pct"),
            # A saturated sentinel second inside the burst must not enter the median.
            sample(5, 0x80 | 96, "saturated"),
            # A diagnostic code second must not enter the median.
            sample(6, 16, "diagnostic"),
            # An absent second must not enter the median.
            sample(7, None, "absent"),
        ]
        windows = spo2_windows(rows)
        self.assertEqual(len(windows), 1)
        self.assertEqual(windows[0].valid_seconds, 5)
        self.assertEqual(windows[0].median_pct, 96)
        # end_unix reflects the last in-band second (4), not the trailing noise.
        self.assertEqual(windows[0].end_unix, 4)

    def test_replayed_seconds_do_not_satisfy_minimum(self):
        rows = burst(0, [96, 97])
        self.assertEqual(spo2_windows(rows * 4), [])

    def test_replay_does_not_change_median_or_count(self):
        rows = burst(0, [91, 96, 96, 97, 98])
        self.assertEqual(spo2_windows(rows + [rows[0]] * 10), spo2_windows(rows))

    def test_off_wrist_and_non_pct_status_do_not_count(self):
        rows = burst(0, [96, 96, 96])
        rows += [replace(sample(3, 96, "pct"), heart_rate=0),
                 sample(4, 96, "diagnostic")]
        self.assertEqual(spo2_windows(rows), [])

    def test_conflicting_eligible_values_are_excluded(self):
        rows = burst(0, [96, 96, 96, 96, 96]) + [sample(0, 99, "pct")]
        self.assertEqual(spo2_windows(rows), [])
        self.assertEqual(spo2_windows(list(reversed(rows))), [])

    def test_two_bursts_separated_by_gap_are_separate_windows(self):
        rows = burst(0, [96, 96, 96, 96, 96]) + burst(1200, [97, 97, 97, 97, 97])
        windows = spo2_windows(rows)
        self.assertEqual(len(windows), 2)
        self.assertEqual([w.start_unix for w in windows], [0, 1200])
        result = nightly_spo2_candidate(rows)
        # median of the two window medians (96 and 97) = 96.5
        self.assertEqual(result.median_pct, 96.5)
        self.assertEqual(result.windows, 2)
        self.assertEqual(result.valid_seconds, 10)

    def test_short_gap_within_burst_does_not_split(self):
        # A 28 s gap is within burst_gap_s (60), so it stays one window.
        rows = burst(0, [96, 96, 96]) + burst(30, [96, 96])
        windows = spo2_windows(rows)
        self.assertEqual(len(windows), 1)
        self.assertEqual(windows[0].valid_seconds, 5)

    def test_nightly_is_median_of_window_medians(self):
        rows = (
            burst(0, [90, 90, 90, 90, 90])       # median 90
            + burst(1200, [96, 96, 96, 96, 96])  # median 96
            + burst(2400, [99, 99, 99, 99, 99])  # median 99
        )
        result = nightly_spo2_candidate(rows)
        self.assertEqual(result.windows, 3)
        self.assertEqual(result.median_pct, 96.0)


if __name__ == "__main__":
    unittest.main()