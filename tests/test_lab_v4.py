"""STRAP Lab V4 production integration, parity, and deficiency-resolution tests."""

from __future__ import annotations

import json
import math
import pathlib
import unittest
from datetime import timezone

from whoop.apple_health_steps import (
    STEP_COUNT_IDENTIFIER,
    aggregate_daily_steps,
    merge_backfill_steps,
)
from whoop.metrics import late_weighted_rmssd, windowed_sleep_hrv
from whoop.records import RecordHeader, V18Sample, V26Waveform
from whoop.research_r26_shadow import V26PulseShadowEstimatorV4
from whoop.titan_lab_v3 import (
    evaluate_gym_set_with_gait_veto,
    extract_titan_v3_extra_features,
)

HRV_FIXTURE = (
    pathlib.Path(__file__).resolve().parent.parent
    / "tools"
    / "research"
    / "hrv_late_weighted_parity_fixture.json"
)


def _wf(unix: int, samples: list[int], accel: float = 0.008) -> V26Waveform:
    return V26Waveform(
        header=RecordHeader(version=26, flags=0x80, record_index=unix, unix=unix, subsec_q15=0),
        samples=samples,
        saturated=False,
        dynamic_accel_g=accel,
        channel_state=1,
        morphology_pass=1,
        burst_seq=1,
    )


class TestLabV4HRVParity(unittest.TestCase):
    def test_late_weighted_parity_fixture(self) -> None:
        data = json.loads(HRV_FIXTURE.read_text(encoding="utf-8"))
        for case in data["cases"]:
            got = late_weighted_rmssd(
                case["values"], case["midpoints"], tuple(case["bounds"])
            )
            self.assertIsNotNone(got, case["name"])
            assert got is not None
            self.assertAlmostEqual(got, case["expected"], places=9, msg=case["name"])

    def test_windowed_sleep_hrv_uses_late_bounds(self) -> None:
        def s(u: int, rr: int) -> V18Sample:
            return V18Sample(
                header=RecordHeader(version=18, flags=0x80, record_index=u, unix=u, subsec_q15=0),
                heart_rate=60,
                rr_intervals_ms=[rr],
                dynamic_accel_g=0.01,
            )

        early = [s(i, 800 if i % 2 == 0 else 820) for i in range(300)]
        late = [s(i, 800 if i % 2 == 0 else 880) for i in range(300, 600)]
        plain = windowed_sleep_hrv(early + late)[0].rmssd_ms
        weighted = windowed_sleep_hrv(early + late, late_weighting_bounds=(0, 600))[0].rmssd_ms
        assert plain is not None and weighted is not None
        self.assertGreater(weighted, plain + 4.0)


class TestLabV4AppleHealthStepHistory(unittest.TestCase):
    def test_watch_iphone_overlap_dedup_and_third_party_exclusion(self) -> None:
        base = 1_795_000_000.0
        records = [
            # Watch writes 1000 steps in [0..600] and 500 in [600..1200]
            {"type": STEP_COUNT_IDENTIFIER, "sourceBundle": "com.apple.health.watch", "startUnix": base, "endUnix": base + 600, "values": {"value": 1000.0}},
            {"type": STEP_COUNT_IDENTIFIER, "sourceBundle": "com.apple.health.watch", "startUnix": base + 600, "endUnix": base + 1200, "values": {"value": 500.0}},
            # iPhone overlaps [300..900] (skipped!) and adds unique [2000..2600] (kept!)
            {"type": STEP_COUNT_IDENTIFIER, "sourceBundle": "com.apple.health.phone", "startUnix": base + 300, "endUnix": base + 900, "values": {"value": 700.0}},
            {"type": STEP_COUNT_IDENTIFIER, "sourceBundle": "com.apple.health.phone", "startUnix": base + 2000, "endUnix": base + 2600, "values": {"value": 300.0}},
            # Third-party WHOOP app copy ignored when first-party Apple Health exists
            {"type": STEP_COUNT_IDENTIFIER, "sourceBundle": "com.whoop.iphone", "startUnix": base + 4000, "endUnix": base + 4600, "values": {"value": 999.0}},
            # Invalid negative/oversize filtered out
            {"type": STEP_COUNT_IDENTIFIER, "sourceBundle": "com.apple.health.watch", "startUnix": base + 5000, "endUnix": base + 5100, "values": {"value": 80_000.0}},
            {"type": STEP_COUNT_IDENTIFIER, "sourceBundle": "com.apple.health.watch", "startUnix": base + 5200, "endUnix": base + 5300, "values": {"value": -5.0}},
        ]
        agg = aggregate_daily_steps(records, default_tz=timezone.utc)
        self.assertEqual(len(agg), 1)
        day = next(iter(agg.values()))
        self.assertEqual(day.steps, 1800)  # 1000 + 500 + 300 (700 overlap + 999 whoop excluded)
        self.assertEqual(day.source_count, 2)
        self.assertEqual(day.skipped_overlaps, 1)

        # Never add Apple Health onto an existing band total
        merged = merge_backfill_steps({day.date_key: 2100}, agg)
        self.assertEqual(merged[day.date_key], 2100)
        merged_missing = merge_backfill_steps({day.date_key: None}, agg)
        self.assertEqual(merged_missing[day.date_key], 1800)

    def test_retains_beyond_two_days_and_respects_timezone(self) -> None:
        records = []
        base = 1_794_000_000.0
        for d in range(30):
            records.append(
                {
                    "type": STEP_COUNT_IDENTIFIER,
                    "sourceBundle": "com.apple.health.watch",
                    "startUnix": base + d * 86_400.0,
                    "endUnix": base + d * 86_400.0 + 300.0,
                    "timezone": "Asia/Kolkata",
                    "values": {"value": 4000.0},
                }
            )
        agg = aggregate_daily_steps(records, default_tz=timezone.utc)
        self.assertEqual(len(agg), 30)


class TestLabV4TitanGyroGravParVeto(unittest.TestCase):
    def test_conjunctive_gpar_veto_keeps_fast_rows_and_blocks_tug(self) -> None:
        # Fast dumbbell row (1.24 s, g_par_r=0.284) kept despite loco_prob=0.55
        d_row = evaluate_gym_set_with_gait_veto(
            {"is_periodic_set": True, "period_s": 1.24},
            locomotion_prob=0.55,
            gyro_grav_par_ratio=0.284,
            borderline_gyro_grav_par_min=0.50,
        )
        self.assertTrue(d_row.accepted)

        # GeoTec TUG (1.24 s, g_par_r=0.715) vetoed
        d_tug = evaluate_gym_set_with_gait_veto(
            {"is_periodic_set": True, "period_s": 1.24},
            locomotion_prob=0.50,
            gyro_grav_par_ratio=0.715,
            borderline_gyro_grav_par_min=0.50,
        )
        self.assertFalse(d_tug.accepted)
        self.assertEqual(d_tug.reason, "borderline_ambulation_veto")

        # Slow squat (2.12 s, g_par_r=0.77 like MHEALTH knees_bending) always kept
        d_sq = evaluate_gym_set_with_gait_veto(
            {"is_periodic_set": True, "period_s": 2.12},
            locomotion_prob=0.80,
            gyro_grav_par_ratio=0.77,
            borderline_gyro_grav_par_min=0.50,
        )
        self.assertTrue(d_sq.accepted)

        # Missing gyro_grav_par_ratio conservatively keeps borderline set when gate enabled
        d_nog = evaluate_gym_set_with_gait_veto(
            {"is_periodic_set": True, "period_s": 1.24},
            locomotion_prob=0.60,
            gyro_grav_par_ratio=None,
            borderline_gyro_grav_par_min=0.50,
        )
        self.assertTrue(d_nog.accepted)

        # Verify 90-degree XY rotation invariance of g_par_r itself
        n = 100
        ax = [0.2 * math.sin(2 * math.pi * 0.8 * i / 25.0) for i in range(n)]
        ay = [0.1 * math.cos(2 * math.pi * 0.8 * i / 25.0) for i in range(n)]
        az = [1.0 + 0.3 * math.sin(2 * math.pi * 0.8 * i / 25.0) for i in range(n)]
        gx = [15.0 * math.sin(2 * math.pi * 0.8 * i / 25.0) for i in range(n)]
        gy = [25.0 * math.cos(2 * math.pi * 0.8 * i / 25.0) for i in range(n)]
        gz = [80.0 * math.sin(2 * math.pi * 0.8 * i / 25.0) for i in range(n)]
        g1 = extract_titan_v3_extra_features(ax, ay, az, gx, gy, gz)[7]
        g2 = extract_titan_v3_extra_features([-y for y in ay], ax, az, [-y for y in gy], gx, gz)[7]
        self.assertAlmostEqual(g1, g2, places=6)


class TestLabV4R26PulseV4(unittest.TestCase):
    def test_v4_prevents_over_halving_resting_pulse_with_alternation(self) -> None:
        # 65 bpm pulse (period ~23.08 samples @ 25 Hz) with alternating beat amplitude
        # that can make 2*lag exceed lag in ACF and trigger false 0.5x halving.
        est = V26PulseShadowEstimatorV4()
        last = None
        for sec in range(10):
            samples = []
            for k in range(25):
                idx = sec * 25 + k
                beat_amp = 1400.0 if int(idx / 23.08) % 2 == 0 else 900.0
                val = 30_000.0 + beat_amp * math.sin(2.0 * math.pi * idx / 23.08)
                samples.append(int(round(val)))
            last = est.ingest(_wf(1_795_000_000 + sec, samples, accel=0.008))
        self.assertIsNotNone(last)
        assert last is not None
        self.assertAlmostEqual(last.bpm, 65.0, delta=3.0)
        self.assertGreater(last.bpm, 55.0)


if __name__ == "__main__":
    unittest.main()
