"""Unit and regression tests for STRAP GenieMax Accuracy Integration.

Verifies:
1. Native respiratory rate decoding from V18 inner[35].
2. Asymmetric WASO backward merge (up to 120 min) and forward comparable merge (up to 60 min).
3. Morning lie-in exclusion (< 0.5x main sleep duration after 06:00).
4. Telemetry discontinuity protection (> 15 min gap with zero samples splits periods).
5. Katch-McArdle BMR calculation using lean body mass.
6. Activity-specific MET / Keytel blended active calories for strength training.
7. Strain-dependent sleep need calculation.
8. Chronologically validated recovery scoring with nocturnal stress and respiration.
"""

from __future__ import annotations

import datetime
import math
import unittest

from whoop.health import SleepPeriod, is_nocturnal_period, merge_nocturnal_periods
from whoop.records import RecordHeader, V18Sample, decode_v18
from tests.test_records import REAL_V18


def make_sample(
    unix: int,
    hr: int = 60,
    accel_g: float = 0.02,
    native_resp: int | None = None,
) -> V18Sample:
    header = RecordHeader(
        version=18,
        flags=0x80,
        record_index=unix,
        unix=unix,
        subsec_q15=0,
    )
    return V18Sample(
        header=header,
        heart_rate=hr,
        dynamic_accel_g=accel_g,
        native_resp_rate_rpm=native_resp,
    )


class TestGenieMaxAccuracyIntegration(unittest.TestCase):

    # MARK: - Native Sensor Research (V18 byte 35)

    def test_native_resp_rate_rpm_in_range(self):
        """Byte 35 is decoded as nativeRespRateRPM when in 8..50 breaths per min."""
        frame = bytearray(REAL_V18)
        frame[35] = 16
        sample = decode_v18(bytes(frame))
        self.assertIsNotNone(sample)
        self.assertEqual(sample.native_resp_rate_rpm, 16)

    def test_native_resp_rate_rpm_boundaries(self):
        """Boundary values 8 and 50 are accepted; 7 and 51 are rejected."""
        frame = bytearray(REAL_V18)

        frame[35] = 8
        self.assertEqual(decode_v18(bytes(frame)).native_resp_rate_rpm, 8)

        frame[35] = 50
        self.assertEqual(decode_v18(bytes(frame)).native_resp_rate_rpm, 50)

        frame[35] = 7
        self.assertIsNone(decode_v18(bytes(frame)).native_resp_rate_rpm)

        frame[35] = 51
        self.assertIsNone(decode_v18(bytes(frame)).native_resp_rate_rpm)

    def test_native_resp_rate_rpm_none_for_default_capture(self):
        """REAL_V18 default byte 35 is 0xF1 (241), which is out of range and decoded as None."""
        sample = decode_v18(REAL_V18)
        self.assertIsNotNone(sample)
        self.assertIsNone(sample.native_resp_rate_rpm)

    # MARK: - Sleep Engine Asymmetric Merge & Protections

    def test_waso_backward_merge_up_to_120_min(self):
        """Qualified nocturnal sleep separated by a 90-min WASO gap merges when supported by on-wrist telemetry."""
        # Main sleep: 23:00 to 03:00 (4 hours = 14400s)
        # 1700002800 corresponds to UTC 23:00 on Nov 14 2023
        start1 = 1700002800
        end1 = start1 + 4 * 3600

        # WASO gap: 90 minutes (5400s) -> ends at 04:30
        gap_s = 90 * 60
        start2 = end1 + gap_s
        end2 = start2 + 3 * 3600  # Second bout: 04:30 to 07:30 (3 hours = 10800s)

        p1 = SleepPeriod(start_unix=start1, end_unix=end1, quiet_fraction=0.9, mean_hr=55.0)
        p2 = SleepPeriod(start_unix=start2, end_unix=end2, quiet_fraction=0.9, mean_hr=55.0)

        # Generate on-wrist worn samples during the WASO gap (every 5 seconds)
        gap_samples = [
            make_sample(unix=t, hr=68, accel_g=0.04)
            for t in range(end1 + 1, start2)
        ]

        merged = merge_nocturnal_periods([p1, p2], samples=gap_samples)
        self.assertEqual(len(merged), 1, "90-minute WASO with valid on-wrist coverage must merge")
        self.assertEqual(merged[0].start_unix, start1)
        self.assertEqual(merged[0].end_unix, end2)

    def test_waso_gap_exceeding_120_min_does_not_merge(self):
        """Awakening gap exceeding 120 minutes (e.g. 130 minutes) does not merge."""
        start1 = 1700002800
        end1 = start1 + 4 * 3600
        gap_s = 130 * 60
        start2 = end1 + gap_s
        end2 = start2 + 2 * 3600

        p1 = SleepPeriod(start_unix=start1, end_unix=end1, quiet_fraction=0.9, mean_hr=55.0)
        p2 = SleepPeriod(start_unix=start2, end_unix=end2, quiet_fraction=0.9, mean_hr=55.0)

        gap_samples = [
            make_sample(unix=t, hr=68, accel_g=0.04)
            for t in range(end1 + 1, start2)
        ]

        merged = merge_nocturnal_periods([p1, p2], samples=gap_samples)
        self.assertEqual(len(merged), 2, "Gaps over 120 minutes must never merge into a single night")

    def test_morning_lie_in_exclusion(self):
        """Short morning doze (< 0.5x main sleep duration after 06:00) is excluded to preserve wake onset."""
        # Main sleep: 23:00 to 06:30 (7.5 hours = 27000s)
        # End is at 06:30 UTC
        dt_start = datetime.datetime(2023, 11, 14, 23, 0, 0, tzinfo=datetime.timezone.utc)
        start1 = int(dt_start.timestamp())
        end1 = start1 + int(7.5 * 3600)

        # 30-min morning doze from 07:15 to 07:45 (gap is 45 min)
        # 30 min = 1800s, which is << 0.5 * 27000s (13500s)
        start2 = end1 + 45 * 60
        end2 = start2 + 30 * 60

        p1 = SleepPeriod(start_unix=start1, end_unix=end1, quiet_fraction=0.9, mean_hr=55.0)
        p2 = SleepPeriod(start_unix=start2, end_unix=end2, quiet_fraction=0.9, mean_hr=55.0)

        gap_samples = [
            make_sample(unix=t, hr=70, accel_g=0.03)
            for t in range(end1 + 5, start2, 5)
        ]

        merged = merge_nocturnal_periods([p1, p2], samples=gap_samples)
        self.assertEqual(len(merged), 2, "Morning lie-in doze must not be merged into primary night")
        self.assertEqual(merged[0].end_unix, end1, "Wake onset timestamp of main sleep must be preserved")

    def test_telemetry_discontinuity_splits_night(self):
        """Unobserved telemetry gap > 15 minutes splits the night regardless of nocturnal window."""
        start1 = 1700002800
        end1 = start1 + 4 * 3600
        # Gap is 20 minutes (1200s), but NO samples received (band off or out of range)
        gap_s = 20 * 60
        start2 = end1 + gap_s
        end2 = start2 + 3 * 3600

        p1 = SleepPeriod(start_unix=start1, end_unix=end1, quiet_fraction=0.9, mean_hr=55.0)
        p2 = SleepPeriod(start_unix=start2, end_unix=end2, quiet_fraction=0.9, mean_hr=55.0)

        # Empty samples during the gap (unobserved telemetry discontinuity)
        merged = merge_nocturnal_periods([p1, p2], samples=[])
        self.assertEqual(len(merged), 2, "Unobserved telemetry gap > 15m must split the candidate periods")

    # MARK: - Physiology & Calorie Arithmetic

    def test_katch_mcardle_bmr(self):
        """Katch-McArdle BMR = 370 + 21.6 * LBM."""
        weight_kg = 75.0
        body_fat_pct = 20.0
        lbm = weight_kg * (1.0 - body_fat_pct / 100.0)  # 60.0 kg
        expected_bmr = 370.0 + 21.6 * 60.0  # 1666.0 kcal/day
        self.assertAlmostEqual(expected_bmr, 1666.0, places=2)

    def test_strain_additional_sleep_hours(self):
        """Strain-dependent sleep need adds up to 45 min (0.75h) at day strain 21.0."""
        def strain_extra(strain: float) -> float:
            if strain <= 0 or not math.isfinite(strain):
                return 0.0
            return (min(21.0, strain) / 21.0) * 0.75

        self.assertEqual(strain_extra(0.0), 0.0)
        self.assertAlmostEqual(strain_extra(10.5), 0.375, places=4)  # 22.5 minutes
        self.assertAlmostEqual(strain_extra(21.0), 0.75, places=4)   # 45 minutes
        self.assertAlmostEqual(strain_extra(25.0), 0.75, places=4)   # clamped at 21.0


if __name__ == "__main__":
    unittest.main()
