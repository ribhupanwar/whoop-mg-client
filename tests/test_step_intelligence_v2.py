"""Tests for Step Intelligence & Automatic Activity Accuracy V2."""

import math
import random
import struct
import time
import unittest

from whoop.step_intelligence_v2 import (
    LiveWorkoutStepAccumulatorPy,
    classify_activity_v2,
    decode_event_124_opaque,
    estimate_steps_adaptive,
    is_valid_gyro_sample,
)


def _synthetic_walk(
    seconds: int,
    spm: float,
    fs: float = 100.0,
    amp: float = 0.20,
    gyro_amp: float = 90.0,
    asym: float = 0.06,
    gyro_valid_flag: bool = True,
) -> tuple[list[float], list[float], list[bool]]:
    freq = spm / 60.0
    n = round(seconds * fs)
    mag, gyro, valid = [], [], []
    for i in range(n):
        t = i / fs
        ax = 0.94 + amp * math.sin(2 * math.pi * freq * t) + asym * math.sin(2 * math.pi * (freq / 2.0) * t)
        ay = 0.35 + 0.12 * math.sin(2 * math.pi * (freq / 2.0) * t)
        az = 0.08 * math.cos(2 * math.pi * (freq / 2.0) * t)
        mag.append(math.sqrt(ax * ax + ay * ay + az * az))
        gx = (gyro_amp * 0.33) * math.sin(2 * math.pi * (freq / 2.0) * t)
        gz = gyro_amp * math.sin(2 * math.pi * freq * t)
        gyro.append(math.sqrt(gx * gx + gz * gz) if gyro_valid_flag else 0.0)
        valid.append(gyro_valid_flag)
    return mag, gyro, valid


def _synthetic_walk_blocks(
    seconds: int,
    spm: float,
    *,
    mode: str = "walk",
    startup_95_99: bool = False,
    inject_gyro_rail: bool = False,
    start_unix: int = 1800000000,
) -> tuple[list[list[tuple[float, float, float]]], list[list[tuple[float, float, float]]], list[int]]:
    freq = spm / 60.0
    accel_blocks, gyro_blocks, unix_list = [], [], []
    for s in range(seconds):
        n = 95 if (startup_95_99 and s == 0) else (99 if (startup_95_99 and s == 1) else 100)
        ab, gb = [], []
        for i in range(n):
            t = s + i / 100.0
            phase = (t * freq) % 1.0
            if mode == "walk":
                impulse = 0.28 * math.exp(-0.5 * ((phase - 0.2) / 0.14) ** 2) - 0.14 * math.exp(-0.5 * ((phase - 0.65) / 0.18) ** 2)
                ax = 0.92 + impulse + 0.06 * math.sin(math.pi * freq * t)
                ay = 0.36 + 0.10 * math.sin(math.pi * freq * t)
                az = 0.06 * math.cos(math.pi * freq * t)
                vx, vy, vz = 35.0 * math.sin(math.pi * freq * t), 15.0, 95.0 * math.sin(2 * math.pi * freq * t)
            elif mode == "run":
                unload = -0.58 * math.exp(-0.5 * ((phase - 0.18) / 0.13) ** 2)
                impact = 1.45 * math.exp(-0.5 * ((phase - 0.52) / 0.065) ** 2)
                ax = 0.90 + unload + impact
                ay = 0.28 + 0.35 * math.sin(2 * math.pi * freq * t)
                az = 0.22 * math.cos(math.pi * freq * t)
                vx, vy, vz = 65.0 * math.sin(math.pi * freq * t), 25.0, 190.0 * math.sin(2 * math.pi * freq * t)
            else:  # ambiguous overlap
                unload = -0.44 * math.exp(-0.5 * ((phase - 0.18) / 0.13) ** 2)
                impact = 1.15 * math.exp(-0.5 * ((phase - 0.52) / 0.07) ** 2)
                ax = 0.91 + unload + impact
                ay = 0.30 + 0.28 * math.sin(2 * math.pi * freq * t)
                az = 0.16 * math.cos(math.pi * freq * t)
                vx, vy, vz = 52.0 * math.sin(math.pi * freq * t), 20.0, 145.0 * math.sin(2 * math.pi * freq * t)
            ab.append((ax, ay, az))
            if inject_gyro_rail and s == 0 and i < 4:
                gb.append((-2000.0, -2000.0, -2000.0))
            else:
                gb.append((vx, vy, vz))
        accel_blocks.append(ab)
        gyro_blocks.append(gb)
        unix_list.append(start_unix + s)
    return accel_blocks, gyro_blocks, unix_list


def _short_bout_signal(num_steps: int, spm: float = 105.0, pre_gait: bool = False) -> tuple[list[float], list[float], list[bool]]:
    fs = 100.0
    n = 2000
    period = 60.0 / spm
    mag = [1.0] * n
    gs = [1.5] * n
    gv = [True] * n
    timestamps = []
    if pre_gait:
        pre = [0.6 + j * period for j in range(8)]
        timestamps.extend(pre)
        timestamps.extend([pre[-1] + 3.2 + j * period for j in range(num_steps)])
    else:
        timestamps.extend([5.0 + j * period for j in range(num_steps)])
    for ts in timestamps:
        c = round(ts * fs)
        for k in range(max(0, c - 25), min(n, c + 26)):
            dt = (k - c) / fs
            mag[k] += 0.24 * math.exp(-0.5 * (dt / 0.08) ** 2) - 0.05 * math.exp(-0.5 * ((dt - 0.16) / 0.10) ** 2)
            gs[k] = max(gs[k], 75.0 * math.exp(-0.5 * (dt / 0.15) ** 2))
    return mag, gs, gv


class TestStepIntelligenceV2(unittest.TestCase):
    def test_cadence_sweep_40_to_220_spm_accuracy_and_quantization_free(self):
        cadences = [40, 50, 67, 83, 97, 113, 137, 153, 167, 173, 185, 197, 210, 220]
        cad_errors = []
        for spm in cadences:
            mag, gyro, valid = _synthetic_walk(60, spm)
            res = estimate_steps_adaptive(mag, 100.0, gyro_speed_dps=gyro, gyro_valid=valid)
            step_err_pct = abs(res.steps - spm) / spm * 100.0
            self.assertLessEqual(step_err_pct, 2.0, f"spm={spm} got={res.steps}")
            cad_err = abs(res.cadence_spm - spm)
            self.assertLessEqual(cad_err, 2.0, f"cad spm={spm} got={res.cadence_spm}")
            cad_errors.append(cad_err)
        self.assertLessEqual(sum(cad_errors) / len(cad_errors), 1.0)

        # Streaming accumulator must not quantize to 60/120/180/240 SPM on prime/non-multiple cadences.
        for spm in (67, 83, 97, 113, 137, 153, 167, 173, 185, 197):
            acc = LiveWorkoutStepAccumulatorPy()
            f = spm / 60.0
            for s in range(35):
                ab = [
                    (0.94 + 0.22 * math.sin(2 * math.pi * f * (s + i / 100.0)),
                     0.35 + 0.10 * math.sin(math.pi * f * (s + i / 100.0)),
                     0.08 * math.cos(math.pi * f * (s + i / 100.0)))
                    for i in range(100)
                ]
                gb = [
                    (30.0 * math.sin(math.pi * f * (s + i / 100.0)),
                     10.0,
                     90.0 * math.sin(2 * math.pi * f * (s + i / 100.0)))
                    for i in range(100)
                ]
                acc.ingest(unix=1000 + s, record_index=10 + s, subsec_q15=0, accel_g=ab, gyro_dps=gb, timestamp_s=float(s))
            _, scad = acc.finalize()
            self.assertIsNotNone(scad)
            self.assertLessEqual(abs(scad - spm), 2.0, f"stream cad spm={spm} got={scad}")

    def test_short_walking_bouts_one_to_six_steps_and_retrospective_credit(self):
        # 1..2 standalone steps remain rejected as isolated bumps.
        for k in (1, 2):
            mag, gs, gv = _short_bout_signal(k, pre_gait=False)
            self.assertEqual(estimate_steps_adaptive(mag, 100.0, gyro_speed_dps=gs, gyro_valid=gv).steps, 0)
        # 3..6 standalone rhythmic steps are retrospectively verified and counted.
        for k in (3, 4, 5, 6):
            mag, gs, gv = _short_bout_signal(k, pre_gait=False)
            self.assertEqual(estimate_steps_adaptive(mag, 100.0, gyro_speed_dps=gs, gyro_valid=gv).steps, k)
        # 2-step resume inside recent gait context qualifies without double counting prior steps.
        mag2, gs2, gv2 = _short_bout_signal(2, pre_gait=True)
        self.assertEqual(estimate_steps_adaptive(mag2, 100.0, gyro_speed_dps=gs2, gyro_valid=gv2).steps, 10)

    def test_restricted_arm_walking_and_non_gait_artifact_rejection(self):
        scenarios = [
            ("shopping_trolley", 0.11, 4.0, True),
            ("holding_smartphone", 0.13, 6.5, True),
            ("carrying_bags", 0.14, 7.5, True),
            ("hands_in_pockets", 0.16, 9.0, True),
            ("treadmill_rails", 0.10, 2.5, True),
            ("minimal_arm_swing", 0.12, 8.0, True),
            ("holding_water_bottle", 0.13, 6.0, True),
            ("missing_gyro", 0.18, 0.0, False),
        ]
        for label, amp, gamp, gvalid in scenarios:
            mag, gs, gv = _synthetic_walk(30, 105.0, amp=amp, gyro_amp=gamp, asym=0.02, gyro_valid_flag=gvalid)
            res = estimate_steps_adaptive(mag, 100.0, gyro_speed_dps=gs, gyro_valid=gv)
            err = abs(res.steps - 52) / 52.0 * 100.0
            self.assertLessEqual(err, 2.0, f"{label} got {res.steps}/52")

        rng = random.Random(123)
        # Vehicle travel: 8 Hz + 14 Hz buzz + bumps, low gyro
        veh_mag = [
            1.0 + 0.09 * math.sin(2 * math.pi * 8.3 * i / 100)
            + 0.07 * math.cos(2 * math.pi * 14.1 * i / 100)
            + (0.4 * math.exp(-((i % 413) - 50) ** 2 / 8.0) if (i % 413) < 100 else 0.0)
            + rng.gauss(0, 0.02)
            for i in range(3000)
        ]
        veh_gs = [3.5 + rng.gauss(0, 1.0) for _ in range(3000)]
        self.assertEqual(estimate_steps_adaptive(veh_mag, 100.0, gyro_speed_dps=veh_gs, gyro_valid=[True] * 3000).steps, 0)

        # Keyboard typing: sharp high-freq micro-taps
        typ_mag = [1.0 + (0.14 if (i % 11 == 0 and rng.random() < 0.7) else rng.gauss(0, 0.015)) for i in range(3000)]
        typ_gs = [5.0 + abs(rng.gauss(0, 2.0)) for _ in range(3000)]
        self.assertEqual(estimate_steps_adaptive(typ_mag, 100.0, gyro_speed_dps=typ_gs, gyro_valid=[True] * 3000).steps, 0)

        # Stationary & short hand shake
        self.assertEqual(estimate_steps_adaptive([1.0] * 4000, 100.0).steps, 0)
        shake_mag = [1.0 + (0.40 * math.sin(2 * math.pi * 4.2 * i / 100) if 1000 <= i < 1200 else rng.gauss(0, 0.005)) for i in range(3000)]
        shake_gs = [220.0 if 1000 <= i < 1200 else 1.5 for i in range(3000)]
        self.assertEqual(estimate_steps_adaptive(shake_mag, 100.0, gyro_speed_dps=shake_gs, gyro_valid=[True] * 3000).steps, 0)

    def test_overlapping_walk_run_uncertain_classifier_hysteresis_and_honest_hr(self):
        # Fast walking at 150-180 SPM must remain "walking" despite exceeding legacy 140 SPM cut-point.
        for spm in (120.0, 150.0, 170.0):
            ab, gb, us = _synthetic_walk_blocks(20, spm, mode="walk")
            summary = classify_activity_v2(accel_blocks_g=ab, gyro_blocks_dps=gb, unix_list=us)
            self.assertEqual(summary.movement_class, "walking", f"walk@{spm} got {summary.movement_class} score={summary.mean_run_score}")
            self.assertEqual(summary.hr_confirmation, "unavailable")
            self.assertGreaterEqual(summary.classification_confidence, 0.70)

        # Slow running at 120-160 SPM must classify as "running" from impact, vertical accel, jerk & unload.
        for spm in (120.0, 140.0, 160.0):
            ab, gb, us = _synthetic_walk_blocks(20, spm, mode="run")
            summary = classify_activity_v2(accel_blocks_g=ab, gyro_blocks_dps=gb, unix_list=us)
            self.assertEqual(summary.movement_class, "running", f"run@{spm} got {summary.movement_class} score={summary.mean_run_score}")
            self.assertGreaterEqual(summary.classification_confidence, 0.70)

        # Borderline ambiguous gait reports "uncertain" rather than forcing a guess.
        ab_u, gb_u, us_u = _synthetic_walk_blocks(20, 148.0, mode="ambig")
        summary_u = classify_activity_v2(accel_blocks_g=ab_u, gyro_blocks_dps=gb_u, unix_list=us_u)
        self.assertEqual(summary_u.movement_class, "uncertain", f"ambig got {summary_u.movement_class} score={summary_u.mean_run_score}")
        self.assertLess(summary_u.classification_confidence, 0.60)

        # Paired HR confirms without fabrication when supplied.
        hr_map = {u: 145 for u in us}
        confirmed = classify_activity_v2(accel_blocks_g=ab, gyro_blocks_dps=gb, unix_list=us, live_hr_bpm=hr_map, baseline_hr_bpm=65.0)
        self.assertEqual(confirmed.hr_confirmation, "confirmed")

    def test_startup_95_99_blocks_gyro_rail_replay_and_finalize_no_loss_no_double_credit(self):
        self.assertFalse(is_valid_gyro_sample(-2000.0, -2000.0, -2000.0))
        self.assertTrue(is_valid_gyro_sample(45.0, -12.0, 90.0))

        ab, gb, us = _synthetic_walk_blocks(30, 108.0, mode="walk", startup_95_99=True, inject_gyro_rail=True)
        acc = LiveWorkoutStepAccumulatorPy()
        for s in range(len(us)):
            acc.ingest(unix=us[s], record_index=100 + s, subsec_q15=(15073 if s == 0 else 15400), accel_g=ab[s], gyro_dps=gb[s], timestamp_s=float(s))
        pre_steps = round(acc.total)
        # Replaying old frame after reconnect must not increase step count.
        acc.reconnect()
        self.assertIsNone(acc.ingest(unix=us[20], record_index=120, subsec_q15=15400, accel_g=ab[20], gyro_dps=gb[20], timestamp_s=31.0))

        # Now stream fresh seconds 30..34 and verify finalize() flushes trailing seconds cleanly without double credit.
        ab2, gb2, us2 = _synthetic_walk_blocks(5, 108.0, mode="walk", start_unix=us[-1] + 1)
        for s in range(len(us2)):
            acc.ingest(unix=us2[s], record_index=130 + s, subsec_q15=15400, accel_g=ab2[s], gyro_dps=gb2[s], timestamp_s=32.0 + s)
        fin_steps, fin_cad = acc.finalize()
        self.assertGreater(fin_steps, pre_steps)
        fin_again, _ = acc.finalize()
        self.assertEqual(fin_again, fin_steps)
        self.assertIsNotNone(fin_cad)
        self.assertLessEqual(abs(fin_cad - 108.0), 2.5)

    def test_rolling_estimator_latency_bounded_and_event_124_opaque(self):
        mag, gs, gv = _synthetic_walk(11, 113.0)
        t0 = time.perf_counter()
        for _ in range(25):
            estimate_steps_adaptive(mag, 100.0, gyro_speed_dps=gs, gyro_valid=gv)
        avg_ms = (time.perf_counter() - t0) / 25.0 * 1000.0
        self.assertLess(avg_ms, 80.0)

        inner = bytearray(24)
        inner[0] = 0x30
        inner[1] = 32
        inner[2] = 124
        inner[3] = 0
        struct.pack_into("<I", inner, 4, 1796465609)
        struct.pack_into("<I", inner, 8, 798228)
        inner[12:16] = bytes([0x01, 0x01, 0x01, 0x03])
        struct.pack_into("<I", inner, 16, 441)
        struct.pack_into("<f", inner, 20, 0.3)
        rec = decode_event_124_opaque(bytes(inner))
        self.assertIsNotNone(rec)
        self.assertEqual(rec.event_id, 124)
        self.assertEqual(rec.unix, 1796465609)

    def test_short_four_step_onset_bout_streaming_matches_batch_and_replay_safe(self):
        peak_times = [0.1336, 0.7971, 1.6324, 2.5504]
        n_total = 1500
        mag = [1.0] * n_total
        gs = [2.0] * n_total
        gv = [True] * n_total
        for pt in peak_times:
            center = round(pt * 100.0)
            for k in range(-24, 25):
                idx = center + k
                if 0 <= idx < n_total:
                    dt = k / 100.0
                    mag[idx] += 0.34 * math.exp(-0.5 * (dt / 0.06) ** 2) - 0.11 * math.exp(-0.5 * ((dt - 0.14) / 0.08) ** 2)
                    gs[idx] += 110.0 * math.exp(-0.5 * (dt / 0.09) ** 2)

        batch = estimate_steps_adaptive(mag, 100.0, gyro_speed_dps=gs, gyro_valid=gv, include_trailing_edge=True)
        self.assertEqual(batch.steps, 4)

        acc = LiveWorkoutStepAccumulatorPy()
        for s in range(15):
            ab = [(mag[s * 100 + i], 0.0, 0.0) for i in range(100)]
            gb = [(0.0, 0.0, gs[s * 100 + i]) for i in range(100)]
            acc.ingest(
                unix=1800020000 + s,
                record_index=s,
                subsec_q15=15400,
                accel_g=ab,
                gyro_dps=gb,
                timestamp_s=float(s),
            )
        fin_steps, fin_cad = acc.finalize()
        self.assertEqual(fin_steps, 4)
        self.assertIsNotNone(fin_cad)
        self.assertLessEqual(abs(fin_cad - batch.cadence_spm), 2.0)

        # Repeated finalize and replaying an old block must remain idempotent.
        self.assertEqual(acc.finalize()[0], 4)
        self.assertIsNone(
            acc.ingest(
                unix=1800020002,
                record_index=2,
                subsec_q15=15400,
                accel_g=[(mag[200 + i], 0.0, 0.0) for i in range(100)],
                gyro_dps=[(0.0, 0.0, gs[200 + i]) for i in range(100)],
                timestamp_s=16.0,
            )
        )
        self.assertEqual(acc.finalize()[0], 4)


if __name__ == "__main__":
    unittest.main()
