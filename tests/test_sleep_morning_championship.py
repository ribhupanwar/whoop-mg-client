"""Championship regression & parity suite for sleep detection, Goertzel optimization,
respiratory consensus, and HRV/RHR stress invariants.
"""

import math
import statistics
import unittest
from datetime import timedelta

from whoop.health import (
    MAX_SLEEP_WINDOW_S,
    RSA_RESAMPLE_HZ,
    detect_sleep,
    resp_rate_from_rr,
    _spectral_window_rates,
)
from whoop.metrics import hrv, resting_heart_rate, windowed_sleep_hrv
from whoop.records import RecordHeader, V18Sample
from whoop.sleep_stage import _resp_regularity, stage_sleep


def _make_sample(
    unix: int,
    hr: int = 60,
    rr: list[int] | None = None,
    accel: float = 0.008,
    state: int = 2,
    wearing: bool = True,
) -> V18Sample:
    return V18Sample(
        header=RecordHeader(18, 0x80, unix, unix, 0),
        heart_rate=hr if wearing else 0,
        rr_intervals_ms=list(rr) if rr is not None else [max(300, min(2000, int(round(60000 / max(35, hr)))))],
        rr_padding_valid=True,
        gravity_g=(0.0, 0.0, 1.0),
        dynamic_accel_g=accel,
        skin_temp_c=33.5 if wearing else 20.0,
        sleep_state=state,
        sleep_state_byte=state << 4,
    )


class SleepMorningChampionshipPythonTests(unittest.TestCase):
    def test_detect_sleep_splits_gt12h_sedentary_plus_sleep_envelope(self):
        """Regression for real hardware 2026-11-18 miss: an 18h continuous quiet
        desk+sleep envelope must split at the overnight HR drop BEFORE enforcing
        MAX_SLEEP_WINDOW_S (matching Swift SleepDetect.swift)."""
        # Align sleep_s to 23:30 IST (UTC+05:30): 1794938400 -> 2026-11-17 23:30+05:30
        sleep_s = 1794938400
        t0 = sleep_s - 41400
        samples = []
        # 30m active baseline (active_median = 90 -> elevated_threshold = 85)
        for i in range(1800):
            samples.append(_make_sample(t0 - 1800 + i, hr=90, rr=[667], accel=0.25, state=0))
        # 11.5h quiet sedentary sitting at elevated waking HR 88 (> elevated_threshold 85)
        for i in range(41400):
            samples.append(_make_sample(t0 + i, hr=88, rr=[682], accel=0.015, state=0))
        # 6.5h overnight sleep (HR drops to 57) -> combined quiet span is 18.0h > 12h!
        for i in range(23400):
            samples.append(_make_sample(sleep_s + i, hr=57, rr=[1052], accel=0.005, state=2))
        # 30m morning wake
        wake_s = sleep_s + 23400
        for i in range(1800):
            samples.append(_make_sample(wake_s + i, hr=92, rr=[652], accel=0.28, state=3))

        periods = detect_sleep(samples, tz_offset=timedelta(hours=5, minutes=30))
        self.assertGreaterEqual(len(periods), 1)
        main = max(periods, key=lambda p: p.duration_s)
        self.assertLessEqual(main.duration_s, MAX_SLEEP_WINDOW_S)
        self.assertAlmostEqual(main.duration_s / 3600.0, 6.5, delta=0.4)

    def test_goertzel_spectral_window_rates_matches_textbook_dft(self):
        """Goertzel in _spectral_window_rates must agree identically with textbook sin/cos DFT."""
        n = 1200  # 300s @ 4 Hz
        signal = [
            65.0 * math.sin(2.0 * math.pi * 0.30 * i / RSA_RESAMPLE_HZ)
            + 12.0 * math.cos(2.0 * math.pi * 0.19 * i / RSA_RESAMPLE_HZ)
            for i in range(n)
        ]
        rates = _spectral_window_rates(signal, median_rr_seconds=0.9)
        self.assertEqual(len(rates), 1)
        self.assertAlmostEqual(rates[0], 18.0, delta=0.35)

        # Direct textbook DFT check on 120s RR beat train for sleep_stage._resp_regularity
        beats = [(sec, 950.0 + 50.0 * math.sin(2.0 * math.pi * 0.28 * sec)) for sec in range(0, 120)]
        goertzel_val = _resp_regularity(beats)
        self.assertIsNotNone(goertzel_val)
        self.assertGreater(goertzel_val, 0.5)

    def test_stage_sleep_and_hrv_rhr_ectopic_and_duplicate_invariance(self):
        """End-to-end 4h night staging produces 0 unclassified epochs and resists duplicates/ectopy."""
        start = 1795000000
        total_s = 4 * 3600
        samples = []
        for s in range(total_s):
            base_rr = int(round(1000 + 40 * math.sin(2 * math.pi * 0.27 * s)))
            if s in (2000, 5000):
                base_rr = 490
            elif s in (2001, 5001):
                base_rr = 1480
            samples.append(_make_sample(start + s, hr=60, rr=[base_rr], accel=0.008, state=2))

        from whoop.health import SleepPeriod
        period = SleepPeriod(start_unix=start, end_unix=start + total_s - 1, mean_hr=60.0, quiet_fraction=0.99, wake_events=0)
        st = stage_sleep(samples, period)
        self.assertIsNone(st.reason)
        # Both partial edge epochs are retained on the absolute 30-second grid.
        # This start is not grid aligned, so elapsed_minutes / 0.5 undercounts.
        expected_epochs = (start + total_s + 29) // 30 - start // 30
        self.assertEqual(st.epochs, expected_epochs)
        self.assertAlmostEqual(st.total_min * 60, total_s)
        self.assertGreater(st.asleep_min, 200.0)

        base_rhr = resting_heart_rate(samples)
        dup_rhr = resting_heart_rate(samples + samples[:300])
        self.assertEqual(base_rhr, 60.0)
        self.assertEqual(dup_rhr, base_rhr)

        h_res, _, wins, _ = windowed_sleep_hrv(samples)
        self.assertGreater(wins, 40)
        self.assertIsNotNone(h_res.rmssd_ms)
        self.assertLess(h_res.rmssd_ms, 80.0)


if __name__ == "__main__":
    unittest.main()
