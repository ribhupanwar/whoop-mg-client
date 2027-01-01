"""Lab V5 unit & parity tests: partial-overlap steps, TITAN upstream cardio safeguard,
and R26 V5 shadow morphology + subharmonic estimator.
"""

from __future__ import annotations

import math
import unittest
from datetime import timezone

from whoop.apple_health_steps import STEP_COUNT_IDENTIFIER, aggregate_daily_steps
from whoop.records import RecordHeader, V26Waveform
from whoop.research_r26_shadow import (
    V26PulseShadowEstimatorV5,
    band_limited_resp_peak,
)
from whoop.titan_lab_v3 import (
    evaluate_gym_set_with_gait_veto,
    extract_titan_v3_extra_features,
)


def _make_v26_stream(seconds: int, hr_bpm: float, *, motion_g: float = 0.005, noisy: bool = False) -> list[V26Waveform]:
    out: list[V26Waveform] = []
    freq = hr_bpm / 60.0
    idx = 0
    for s in range(seconds):
        samples = []
        for j in range(25):
            t = s + j / 25.0
            # Clean asymmetric pulsatile PPG waveform (primary peak + small dicrotic notch)
            val = 100_000.0 + 1800.0 * math.sin(2.0 * math.pi * freq * t) + 450.0 * math.sin(4.0 * math.pi * freq * t + 0.6)
            if noisy:
                val += 1800.0 * math.sin(2.0 * math.pi * (0.37 * (s % 5 + 1)) * t + j * 0.9)
            samples.append(int(round(val)))
        header = RecordHeader(
            version=26,
            flags=0x80,
            record_index=idx,
            unix=1_780_000_000 + s,
            subsec_q15=0,
        )
        out.append(
            V26Waveform(
                header=header,
                burst_seq=1,
                channel_state=1,
                samples=samples,
                saturated=False,
                morphology_pass=1,
                dynamic_accel_g=motion_g,
            )
        )
        idx += 1
    return out


class TestLabV5(unittest.TestCase):
    def test_apple_health_partial_overlap_preserves_uncovered_steps(self) -> None:
        base = 1_780_000_000.0
        records = [
            {
                "type": STEP_COUNT_IDENTIFIER,
                "sourceBundle": "com.apple.health.watch",
                "startUnix": base + 1000.0,
                "endUnix": base + 1060.0,
                "timezone": "UTC",
                "values": {"value": 500.0},
            },
            {
                "type": STEP_COUNT_IDENTIFIER,
                "sourceBundle": "com.apple.health.watch",
                "startUnix": base + 1300.0,
                "endUnix": base + 1360.0,
                "timezone": "UTC",
                "values": {"value": 500.0},
            },
            {
                "type": STEP_COUNT_IDENTIFIER,
                "sourceBundle": "com.apple.health.iphone",
                "startUnix": base + 1000.0,
                "endUnix": base + 1600.0,
                "timezone": "UTC",
                "values": {"value": 500.0},
            },
            {
                "type": STEP_COUNT_IDENTIFIER,
                "sourceBundle": "com.whoop.iphone",
                "startUnix": base,
                "endUnix": base + 86_400.0,
                "timezone": "UTC",
                "values": {"value": 9500.0},
            },
        ]
        # Default strict policy skips overlapping lower-precedence intervals (no uniform rate assumption)
        agg_strict = aggregate_daily_steps(records, default_tz=timezone.utc)
        self.assertEqual(len(agg_strict), 1)
        day_strict = next(iter(agg_strict.values()))
        self.assertEqual(day_strict.steps, 1000)
        self.assertEqual(day_strict.skipped_overlaps, 1)
        self.assertFalse(day_strict.has_estimated_partial_overlap)

        # Explicit proportional policy credits uncovered 80% of 500 (400) -> 1400; WHOOP excluded.
        agg_prop = aggregate_daily_steps(records, default_tz=timezone.utc, policy="proportional_uncovered")
        self.assertEqual(len(agg_prop), 1)
        day_prop = next(iter(agg_prop.values()))
        self.assertEqual(day_prop.steps, 1400)
        self.assertEqual(day_prop.skipped_overlaps, 1)
        self.assertTrue(day_prop.has_estimated_partial_overlap)

        from whoop.apple_health_steps import resolve_effective_steps
        self.assertEqual(resolve_effective_steps(120, 7500, band_coverage="partial"), (7500, "apple_health_replaces_partial_band"))
        self.assertEqual(resolve_effective_steps(7800, 7500, band_coverage="complete"), (7800, "band"))
        self.assertEqual(resolve_effective_steps(120, 7500, band_coverage="unknown"), (120, "band"))

    def test_apple_health_dst_and_midnight_bucketing(self) -> None:
        # 2026-03-08 06:30 UTC == 01:30 EST; 2026-03-08 08:30 UTC == 04:30 EDT (same local day in NY)
        # 2026-03-08 04:30 UTC == 2026-03-07 23:30 EST (prior local day in NY)
        records = [
            {
                "type": STEP_COUNT_IDENTIFIER,
                "sourceBundle": "com.apple.health.watch",
                "startUnix": 1_772_944_200.0,  # 2026-03-08 04:30 UTC -> 2026-03-07 EST
                "endUnix": 1_772_944_260.0,
                "timezone": "America/New_York",
                "values": {"value": 100.0},
            },
            {
                "type": STEP_COUNT_IDENTIFIER,
                "sourceBundle": "com.apple.health.watch",
                "startUnix": 1_772_951_400.0,  # 2026-03-08 06:30 UTC -> 2026-03-08 EST
                "endUnix": 1_772_951_460.0,
                "timezone": "America/New_York",
                "values": {"value": 200.0},
            },
            {
                "type": STEP_COUNT_IDENTIFIER,
                "sourceBundle": "com.apple.health.watch",
                "startUnix": 1_772_958_600.0,  # 2026-03-08 08:30 UTC -> 2026-03-08 EDT
                "endUnix": 1_772_958_660.0,
                "timezone": "America/New_York",
                "values": {"value": 300.0},
            },
        ]
        agg = aggregate_daily_steps(records, default_tz=timezone.utc)
        self.assertEqual(agg["2026-03-07"].steps, 100)
        self.assertEqual(agg["2026-03-08"].steps, 500)

    def test_titan_upstream_cardio_preserves_fast_rowing(self) -> None:
        dec = evaluate_gym_set_with_gait_veto(
            {"is_periodic_set": True, "period_s": 1.22},
            locomotion_prob=0.65,
            gyro_grav_par_ratio=0.62,
            borderline_gyro_grav_par_min=0.50,
            is_cardio_upstream=True,
        )
        self.assertFalse(dec.accepted)
        self.assertEqual(dec.reason, "upstream_cardio_preserved")

        # 90-degree XY rotation invariance check
        n = 125
        ax = [0.05 * math.sin(2.0 * math.pi * 1.2 * i / 25.0) for i in range(n)]
        ay = [0.08 * math.cos(2.0 * math.pi * 1.2 * i / 25.0) for i in range(n)]
        az = [1.0 + 0.12 * math.sin(2.0 * math.pi * 1.8 * i / 25.0) for i in range(n)]
        gx = [12.0 * math.sin(2.0 * math.pi * 0.9 * i / 25.0) for i in range(n)]
        gy = [8.0 * math.cos(2.0 * math.pi * 0.9 * i / 25.0) for i in range(n)]
        gz = [45.0 * math.sin(2.0 * math.pi * 0.9 * i / 25.0) for i in range(n)]
        f1 = extract_titan_v3_extra_features(ax, ay, az, gx, gy, gz, sample_rate_hz=25.0)
        f2 = extract_titan_v3_extra_features([-v for v in ay], ax, az, [-v for v in gy], gx, gz, sample_rate_hz=25.0)
        for a, b in zip(f1, f2):
            self.assertAlmostEqual(a, b, places=12)

        from whoop.titan_lab_v3 import evaluate_temporal_gym_gait_veto
        # Single-window spike (len=1 < 2) must NOT trigger borderline veto
        spike = evaluate_temporal_gym_gait_veto(
            {"is_periodic_set": True, "period_s": 1.25},
            trailing_locomotion_probs=[0.75],
            gyro_grav_par_ratio=0.72,
        )
        self.assertTrue(spike.accepted)
        # Sustained locomotion context triggers borderline veto cleanly
        sustained = evaluate_temporal_gym_gait_veto(
            {"is_periodic_set": True, "period_s": 1.25},
            trailing_locomotion_probs=[0.62, 0.58, 0.65],
            gyro_grav_par_ratio=0.72,
        )
        self.assertFalse(sustained.accepted)
        self.assertEqual(sustained.reason, "borderline_ambulation_veto")

    def test_r26_v5_shadow_accepts_clean_and_rejects_noisy_morphology(self) -> None:
        est_clean = V26PulseShadowEstimatorV5(max_template_mse=0.08)
        accepted = [est_clean.ingest(rec) for rec in _make_v26_stream(12, 64.0)]
        valid = [r for r in accepted if r is not None]
        self.assertGreater(len(valid), 0)
        self.assertLess(abs(valid[-1].bpm - 64.0), 1.5)
        self.assertIsNone(est_clean.last_result.rejected_reason)

        est_noisy = V26PulseShadowEstimatorV5(max_template_mse=0.08)
        noisy_res = [est_noisy.ingest(rec) for rec in _make_v26_stream(12, 64.0, noisy=True)]
        self.assertEqual([r for r in noisy_res if r is not None], [])

    def test_mayer_wave_drift_not_reported_as_respiration(self) -> None:
        # Pure 0.05 Hz Mayer-wave drift (bin 2 -> 3 rpm) has zero power in 9-24 rpm band (bins 6-16)
        mayer = [100.0 * math.sin(2.0 * math.pi * 0.05 * t) for t in range(40)]
        self.assertIsNone(band_limited_resp_peak(mayer))


if __name__ == "__main__":
    unittest.main()
