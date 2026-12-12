import math
import unittest

from whoop.health import SleepPeriod
from whoop.records import RecordHeader, V18Sample
from whoop.sleep_stage import (
    SleepStageShadowOptions,
    _transition_table,
    stage_sleep,
    stage_sleep_shadow,
)


def _make_synthetic_night(duration_s: int = 7 * 3600, start_unix: int = 1_795_000_000) -> list[V18Sample]:
    """Synthetic 7-hour night with Deep (early), Light (middle/late), REM cycles, and a quiet-awake block."""
    samples: list[V18Sample] = []
    for offset in range(duration_s):
        t = start_unix + offset
        hour = offset / 3600.0
        # Default quiet Light sleep baseline
        hr = 62
        rr = [965.0]
        dyn = 0.01
        state = 2
        grav = (0.0, 0.0, 1.0)

        if 0.0 <= hour < 0.25:
            # Quiet awake before sleep onset (elevated HR + variability, low motion)
            hr = 76 + (offset % 7) - 3
            rr = [780.0 + (offset % 5) * 18.0]
            state = 3
        elif 0.5 <= hour < 1.5 or 2.2 <= hour < 3.0:
            # Deep (SWS): low flat HR, high RMSSD (parasympathetic), very still
            hr = 54
            rr = [1100.0 + (35.0 if offset % 2 == 0 else -35.0)]
        elif 1.6 <= hour < 2.0 or 4.5 <= hour < 5.1 or 6.0 <= hour < 6.5:
            # REM: moderately higher HR, higher SDNN/RMSSD ratio (slow modulation), still
            hr = 66 + int(4 * math.sin(offset / 20.0))
            rr = [900.0 + 70.0 * math.sin(offset / 25.0)]
        elif 3.4 <= hour < 3.7:
            # Mid-night quiet-awake episode (corroborated HR + variability elevation)
            hr = 78 + int(5 * math.sin(offset / 7.0))
            rr = [760.0 + (offset % 6) * 15.0]
            state = 3
        elif 5.2 <= hour < 6.0:
            # Late-night Light sleep with brief 60s autonomic ripples (tests REM fragmentation guard)
            ripple = 4 if (offset % 300) < 60 else 0
            hr = 61 + ripple
            rr = [980.0 + 25.0 * math.sin(offset / 18.0)]

        hdr = RecordHeader(version=18, flags=0, record_index=offset, unix=t, subsec_q15=0)
        samples.append(
            V18Sample(
                header=hdr,
                heart_rate=hr,
                rr_intervals_ms=rr,
                gravity_g=grav,
                dynamic_accel_g=dyn,
                sleep_state=state,
            )
        )
    return samples


class SleepStageV5ShadowTests(unittest.TestCase):
    def test_default_shadow_options_match_v1_exactly(self):
        samples = _make_synthetic_night(duration_s=3 * 3600)
        period = SleepPeriod(
            start_unix=samples[0].unix,
            end_unix=samples[-1].unix,
            quiet_fraction=1.0,
            mean_hr=62.0,
        )
        v1 = stage_sleep(samples, period)
        shadow_default = stage_sleep_shadow(samples, period, SleepStageShadowOptions())
        self.assertEqual(v1, shadow_default)

    def test_transition_table_rows_remain_normalized_under_v5_and_extreme_scales(self):
        for opts in (
            SleepStageShadowOptions(),
            SleepStageShadowOptions.candidate_v4_quality_gated(),
            SleepStageShadowOptions.candidate_v5(),
            SleepStageShadowOptions(light_to_deep_scale=50.0, light_to_rem_scale=50.0, deep_to_light_scale=50.0),
            SleepStageShadowOptions(light_to_deep_scale=-5.0, light_to_rem_scale=float("nan"), deep_to_light_scale=0.0),
        ):
            table = _transition_table(opts)
            for src, row in table.items():
                self.assertAlmostEqual(sum(row.values()), 1.0, places=9, msg=f"row {src} sum != 1")
                for tgt, val in row.items():
                    self.assertGreaterEqual(val, 0.0, msg=f"{src}->{tgt} negative")
                    self.assertLessEqual(val, 1.0, msg=f"{src}->{tgt} > 1")

    def test_v5_detects_quiet_awake_and_consolidates_rem_vs_v4_qg(self):
        samples = _make_synthetic_night(duration_s=7 * 3600)
        period = SleepPeriod(
            start_unix=samples[0].unix,
            end_unix=samples[-1].unix,
            quiet_fraction=1.0,
            mean_hr=62.0,
        )
        v1 = stage_sleep(samples, period)
        v4q = stage_sleep_shadow(samples, period, SleepStageShadowOptions.candidate_v4_quality_gated())
        v5 = stage_sleep_shadow(samples, period, SleepStageShadowOptions.candidate_v5())

        # Quiet-awake block + pre-onset wake should be recovered in V4Q and V5 vs V1.
        self.assertGreater(v5.wake_min, v1.wake_min)
        self.assertGreaterEqual(v5.wake_min, 25.0)

        # V5 should never inflate REM above V4Q and should preserve consolidated stages.
        self.assertLessEqual(v5.rem_min, v4q.rem_min + 0.5)
        v5_rem_bouts = sum(1 for s in v5.segments if s.stage == "rem")
        v4_rem_bouts = sum(1 for s in v4q.segments if s.stage == "rem")
        self.assertLessEqual(v5_rem_bouts, v4_rem_bouts)
        self.assertGreater(v5.deep_min, 0.0)
        self.assertGreater(v5.light_min, 0.0)

    def test_refuses_staging_when_hr_coverage_insufficient(self):
        samples = _make_synthetic_night(duration_s=600)
        # Keep only 10% of HR samples -> must refuse staging
        sparse = samples[:60]
        period = SleepPeriod(
            start_unix=samples[0].unix,
            end_unix=samples[-1].unix,
            quiet_fraction=1.0,
            mean_hr=62.0,
        )
        res = stage_sleep_shadow(sparse, period, SleepStageShadowOptions.candidate_v5())
        self.assertEqual(res.segments, [])
        self.assertIsNotNone(res.reason)


if __name__ == "__main__":
    unittest.main()
