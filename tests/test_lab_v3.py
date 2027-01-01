"""STRAP Lab V3 regression & cross-language parity tests (Phases 1, 5, 6, 7)."""

from __future__ import annotations

import math
import unittest

from whoop.metrics import late_weighted_rmssd, windowed_sleep_hrv
from whoop.records import RecordHeader, V18Sample, V26Waveform
from whoop.research_r26_shadow import V26PulseShadowEstimatorV3, band_limited_resp_peak
from whoop.spo2_windows import high_signal_spo2_candidate
from whoop.titan_lab_v3 import (
    accept_hybrid_conformal_mahal,
    evaluate_gym_set_with_gait_veto,
    extract_titan_v3_extra_features,
    fit_hybrid_conformal_mahal_gate,
)


def _v18(
    unix: int,
    *,
    hr: int = 60,
    rr: list[int] | None = None,
    accel: float | None = 0.02,
    spo2_raw: int | None = None,
    spo2_pct: int | None = None,
    spo2_status: str | None = "absent",
    psnr_a: int | None = None,
    status_words: tuple[int | None, int | None, int | None] = (None, None, None),
) -> V18Sample:
    return V18Sample(
        header=RecordHeader(version=18, flags=0x80, record_index=unix, unix=unix, subsec_q15=0),
        heart_rate=hr,
        rr_intervals_ms=rr if rr is not None else [],
        dynamic_accel_g=accel,
        spo2_candidate_raw=spo2_raw,
        spo2_candidate_pct=spo2_pct,
        spo2_candidate_status=spo2_status,
        psnr_a=psnr_a,
        status_word=status_words[0],
        status_word_1=status_words[1],
        status_word_2=status_words[2],
    )


class Phase1WindowedSleepHRVParityTests(unittest.TestCase):
    """Exact Python twins of Swift AnalysisTests.swift:2236-2277 & LateNightHRVResearchTests."""

    def test_averages_multiple_windows_and_rejects_overcounted(self) -> None:
        w1 = [_v18(i, rr=[800 if i % 2 == 0 else 820]) for i in range(300)]
        w2 = [_v18(i, rr=[800 if i % 2 == 0 else 840]) for i in range(300, 600)]
        w3 = [_v18(i, rr=[800 if i % 2 == 0 else 860]) for i in range(600, 900)]
        over = [_v18(i, rr=[800, 900, 800]) for i in range(900, 1200)]
        res, secs, n_win, used_sws = windowed_sleep_hrv(w1 + w2 + w3 + over, window_seconds=300)
        self.assertEqual(n_win, 3)
        self.assertEqual(secs, 900)
        self.assertFalse(used_sws)
        self.assertIsNotNone(res.rmssd_ms)
        assert res.rmssd_ms is not None
        self.assertAlmostEqual(res.rmssd_ms, 40.0, delta=0.5)

    def test_late_weighted_rmssd_parity_and_guards(self) -> None:
        # Matches Swift LateNightHRVResearchTests: bounds 0..<600, midpoints [150, 450]
        # weights = [1.25, 1.75] -> (20*1.25 + 60*1.75) / 3.0 = 130/3
        val = late_weighted_rmssd([20.0, 60.0], [150.0, 450.0], (0, 600))
        self.assertIsNotNone(val)
        assert val is not None
        self.assertAlmostEqual(val, 130.0 / 3.0, places=6)
        self.assertIsNone(late_weighted_rmssd([], [], (0, 600)))
        self.assertIsNone(late_weighted_rmssd([20.0], [], (0, 600)))
        self.assertIsNone(late_weighted_rmssd([float("nan")], [150.0], (0, 600)))
        self.assertIsNone(late_weighted_rmssd([20.0], [150.0], (600, 600)))

    def test_fallback_cannot_restore_rejected_beat_duration(self) -> None:
        inflated = [_v18(i, hr=65, accel=0.01, rr=[800, 840]) for i in range(600)]
        res, secs, n_win, _ = windowed_sleep_hrv(inflated)
        self.assertIsNone(res.rmssd_ms)
        self.assertEqual(secs, 0)
        self.assertEqual(n_win, 0)

    def test_negative_motion_and_sparse_bucket_rejected(self) -> None:
        neg = [_v18(i, accel=-0.1, rr=[800 if i % 2 == 0 else 840]) for i in range(300)]
        self.assertIsNone(windowed_sleep_hrv(neg)[0].rmssd_ms)
        dense = [_v18(i, rr=[800 if i % 2 == 0 else 840]) for i in range(300)]
        sparse_h = [_v18(i, rr=[800 if i % 2 == 0 else 950]) for i in range(300, 320)]
        sparse_t = [_v18(i, rr=[800 if i % 2 == 0 else 950]) for i in range(580, 600)]
        res, secs, n_win, _ = windowed_sleep_hrv(dense + sparse_h + sparse_t, window_seconds=300)
        self.assertEqual(n_win, 1)
        self.assertEqual(secs, 300)
        assert res.rmssd_ms is not None
        self.assertAlmostEqual(res.rmssd_ms, 40.0, delta=0.5)

    def test_late_weighting_shifts_toward_late_night_windows(self) -> None:
        early = [_v18(i, rr=[800 if i % 2 == 0 else 820]) for i in range(300)]
        late = [_v18(i, rr=[800 if i % 2 == 0 else 860]) for i in range(300, 600)]
        plain = windowed_sleep_hrv(early + late)[0].rmssd_ms
        weighted = windowed_sleep_hrv(early + late, late_weighting_bounds=(0, 600))[0].rmssd_ms
        assert plain is not None and weighted is not None
        self.assertGreater(weighted, plain)


class Phase5TitanLabV3Tests(unittest.TestCase):
    def test_extra_features_90deg_rotation_invariant(self) -> None:
        n = 125
        ax = [0.2 * math.sin(2 * math.pi * 1.8 * i / 25.0) for i in range(n)]
        ay = [0.1 * math.cos(2 * math.pi * 1.8 * i / 25.0) for i in range(n)]
        az = [1.0 + 0.35 * math.sin(2 * math.pi * 1.8 * i / 25.0) for i in range(n)]
        gx = [30.0 * math.cos(2 * math.pi * 0.9 * i / 25.0) for i in range(n)]
        gy = [15.0 * math.sin(2 * math.pi * 0.9 * i / 25.0) for i in range(n)]
        gz = [10.0 * math.sin(2 * math.pi * 1.8 * i / 25.0) for i in range(n)]
        f1 = extract_titan_v3_extra_features(ax, ay, az, gx, gy, gz, sample_rate_hz=25.0)
        # Rotate 90 degrees about Z
        f2 = extract_titan_v3_extra_features(
            [-v for v in ay], ax, az, [-v for v in gy], gx, gz, sample_rate_hz=25.0
        )
        self.assertEqual(len(f1), 8)
        for a, b in zip(f1, f2):
            self.assertAlmostEqual(a, b, places=6)

    def test_hybrid_conformal_mahal_fence_rejects_high_prob_ood(self) -> None:
        labels = ["walking"] * 10
        probs = [0.85 + 0.01 * (i % 5) for i in range(10)]
        margins = [0.70] * 10
        zcs = [0.8 + 0.08 * i for i in range(10)]
        gate = fit_hybrid_conformal_mahal_gate(labels, labels, probs, margins, zcs)
        ok_in, _, r_in = accept_hybrid_conformal_mahal("walking", 0.88, 0.70, 1.0, gate)
        ok_ood, _, r_ood = accept_hybrid_conformal_mahal("walking", 0.99, 0.98, 2.5, gate)
        self.assertTrue(ok_in)
        self.assertEqual(r_in, "accepted")
        self.assertFalse(ok_ood)
        self.assertEqual(r_ood, "class_mahalanobis_fence")

    def test_two_tier_upstream_gait_veto(self) -> None:
        # Tier 1: walking cadence 0.80 s vetoed regardless of RMS/loco_prob
        d_tug_fast = evaluate_gym_set_with_gait_veto({"is_periodic_set": True, "period_s": 0.80})
        self.assertFalse(d_tug_fast.accepted)
        self.assertEqual(d_tug_fast.reason, "gait_cadence_veto")
        # Tier 2: borderline 1.24 s TUG with high loco_prob & p_walk vetoed
        d_tug_b = evaluate_gym_set_with_gait_veto(
            {"is_periodic_set": True, "period_s": 1.24},
            locomotion_prob=0.50,
            p_walk_band=0.70,
            borderline_p_walk_min=0.30,
        )
        self.assertFalse(d_tug_b.accepted)
        self.assertEqual(d_tug_b.reason, "borderline_ambulation_veto")
        # Fast dumbbell row (1.24 s, low heel-strike band power) kept when p_walk guard active
        d_row = evaluate_gym_set_with_gait_veto(
            {"is_periodic_set": True, "period_s": 1.24},
            locomotion_prob=0.55,
            p_walk_band=0.19,
            borderline_p_walk_min=0.30,
        )
        self.assertTrue(d_row.accepted)
        # Normal resistance set (2.12 s squat) always kept even if loco_prob is elevated
        d_sq = evaluate_gym_set_with_gait_veto(
            {"is_periodic_set": True, "period_s": 2.12},
            locomotion_prob=0.80,
        )
        self.assertTrue(d_sq.accepted)


class Phase6And7Tests(unittest.TestCase):
    def test_band_limited_resp_ignores_mayer_wave_drift(self) -> None:
        # 15 rpm = bin 10 in 40s window, buried under 10x amplitude 3 rpm (bin 2) drift
        sig = [
            10.0 * math.sin(2.0 * math.pi * 2.0 * t / 40.0)
            + 1.0 * math.sin(2.0 * math.pi * 10.0 * t / 40.0)
            for t in range(40)
        ]
        res = band_limited_resp_peak(sig, min_band_conc=0.65)
        self.assertIsNotNone(res)
        assert res is not None
        bin_idx, band_conc, low_frac, rpm = res
        self.assertEqual(bin_idx, 10)
        self.assertGreater(low_frac, 0.90)
        self.assertGreater(band_conc, 0.80)
        self.assertAlmostEqual(rpm, 15.0, delta=0.3)

    def test_r26_pulse_v3_rejects_high_motion_and_accepts_clean_still(self) -> None:
        est = V26PulseShadowEstimatorV3()
        # 1 Hz sine = 60 bpm at 25 Hz
        last = None
        for sec in range(10):
            samples = [int(round(1000.0 * math.sin(2.0 * math.pi * (sec * 25 + j) / 25.0))) for j in range(25)]
            rec = V26Waveform(
                header=RecordHeader(version=26, flags=0x80, record_index=sec, unix=100 + sec, subsec_q15=0),
                samples=samples,
                saturated=False,
                dynamic_accel_g=0.01,
                channel_state=1,
                morphology_pass=1,
                burst_seq=1,
            )
            last = est.ingest(rec)
        self.assertIsNotNone(last)
        assert last is not None
        self.assertAlmostEqual(last.bpm, 60.0, delta=0.5)
        # Sustained >0.05 g motion pushing 8-second window median above 0.05 g is rejected.
        hi_out = last
        for sec in range(10, 16):
            rec_hi = V26Waveform(
                header=RecordHeader(version=26, flags=0x80, record_index=sec, unix=100 + sec, subsec_q15=0),
                samples=[int(round(1000.0 * math.sin(2.0 * math.pi * (sec * 25 + j) / 25.0))) for j in range(25)],
                saturated=False,
                dynamic_accel_g=0.12,
                channel_state=1,
                morphology_pass=1,
                burst_seq=1,
            )
            hi_out = est.ingest(rec_hi)
        self.assertIsNone(hi_out)

    def test_high_signal_spo2_parity_filters_conflict_saturation_and_low_psnr(self) -> None:
        clean = [
            _v18(1000 + i, accel=0.01, spo2_raw=96, spo2_pct=96, spo2_status="pct", psnr_a=38)
            for i in range(6)
        ]
        # Conflicting replay at unix 1002 excluded; 5 clean remain -> accepted!
        conflict = _v18(1002, accel=0.01, spo2_raw=91, spo2_pct=91, spo2_status="pct", psnr_a=38)
        # Low pSNR burst rejected
        low_psnr = [
            _v18(2000 + i, accel=0.01, spo2_raw=92, spo2_pct=92, spo2_status="pct", psnr_a=30)
            for i in range(6)
        ]
        # Saturated optical status word (upper nibble != 0) rejected
        sat = [
            _v18(
                3000 + i,
                accel=0.01,
                spo2_raw=93,
                spo2_pct=93,
                spo2_status="pct",
                psnr_a=40,
                status_words=(0x1000, 0x0001, 0x0002),
            )
            for i in range(6)
        ]
        out = high_signal_spo2_candidate(clean + [conflict] + low_psnr + sat)
        self.assertEqual(out.accepted_windows, 1)
        self.assertEqual(out.accepted_seconds, 5)
        self.assertEqual(out.candidate_median, 96.0)


if __name__ == "__main__":
    unittest.main()
