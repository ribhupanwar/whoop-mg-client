"""Tests for continuous automatic workout intelligence, gym sets/reps, and quality checks."""

import math
import statistics
import unittest
from dataclasses import replace

from whoop.accuracy.quality import SensorQualityMonitor
from whoop.continuous_activity_intelligence import (
    MotionSourceProvenance,
    R21SecondSummary,
    SportKind,
    _elliptical_signature_score,
    _provenance_step_rate_spm,
    _rowing_signature_score,
    _score_window,
    detect_continuous_workouts,
    evaluate_shadow_gym_ood,
)
from whoop.gym_exercise_intelligence import (
    BiomechanicalFamily,
    ExerciseFamily,
    ExerciseKind,
    RepEvent,
    StationaryHandState,
    analyze_gym_session,
    biomechanical_family,
    build_temporal_rep_window_11ch,
    classify_canonical_shadow_56d,
    classify_exercise_window,
    classify_hierarchical_shadow_65d,
    classify_shadow_70d,
    classify_stationary_vs_rest,
    count_low_amplitude_reps,
    count_reps_causal,
    detect_rep_events,
    embed_biomech_hybrid_79d,
    embed_canonical_hierarchical_62d,
    embed_canonical_hierarchical_78d,
    embed_canonical_temporal_56d,
    embed_hybrid_65d,
    embed_hybrid_81d,
    embed_motion_window,
    embed_motion_window_64d,
    embed_motion_window_70d,
    exercise_family,
    extract_stationary_hand_features,
    fit_canonical_multi_centroid,
    fit_fisher_centered_multi_centroid,
    load_default_v9_subspace_ood_model,
    score_biomech_hierarchical,
    score_canonical_multi_centroid,
    score_fisher_centered_multi_centroid,
    score_pca_subspace_ood,
    score_subspace_ood_gate,
)
from whoop.records import IMUBuffer, RecordHeader, V18Sample, V22Tag6WireFields

AUX_OFFSETS = (24, 26, 27, 30, 31, 32, 53, 54, 56, 97, 98, 99)


def _v18(
    unix: int,
    *,
    hr: int = 62,
    dyn: float = 0.01,
    gx: float = 0.0,
    gy: float = 0.0,
    gz: float = 1.0,
    steps: int = 0,
    gait: int = 0,
    sw_override: int = 0,
    opt_q: int = 210,
    spectral_bin: int = 0,
    psnr_a: int = 20,
    status0: int = 0,
) -> V18Sample:
    raw = {24: 0, 26: 0, 27: 0, 30: 0, 31: 0, 32: opt_q, 53: 0, 54: 0, 56: sw_override, 97: spectral_bin, 98: 64, 99: 64}
    return V18Sample(
        header=RecordHeader(version=18, flags=0x80, record_index=unix, unix=unix, subsec_q15=0),
        heart_rate=hr,
        rr_intervals_ms=[int(round(60000 / max(40, hr)))],
        dynamic_accel_g=dyn,
        gravity_g=(gx, gy, gz),
        step_motion_counter=steps,
        activity_class=gait,
        skin_temp_c=34.0,
        psnr_a=psnr_a,
        psnr_b=20,
        status_word=status0,
        status_word_1=1,
        status_word_2=2,
        auxiliary_diagnostic_bytes=tuple(raw[k] for k in AUX_OFFSETS),
    )


def _synth_gym_wave(seconds: float, hz: float, rep_hz: float, gx_dc: float, gy_dc: float, gz_dc: float, ax_amp: float, ay_amp: float, az_amp: float, gyro_amp_dps: float):
    n = int(round(seconds * hz))
    ax, ay, az, gx, gy, gz = [], [], [], [], [], []
    w = 2.0 * math.pi * rep_hz
    for i in range(n):
        t = i / hz
        s = math.sin(w * t)
        ax.append(gx_dc + ax_amp * s)
        ay.append(gy_dc + ay_amp * s)
        az.append(gz_dc + az_amp * s)
        gx.append(gyro_amp_dps * math.cos(w * t))
        gy.append(0.3 * gyro_amp_dps * math.sin(w * t))
        gz.append(0.2 * gyro_amp_dps * math.cos(w * t))
    return ax, ay, az, gx, gy, gz


class TestContinuousAndGymIntelligence(unittest.TestCase):
    def test_elliptical_signature_requires_observed_motion_evidence(self):
        case = [0.10, 0.12] * 15
        self.assertAlmostEqual(_elliptical_signature_score(case, 0, 110, 0.01), 0.25)
        self.assertAlmostEqual(_elliptical_signature_score([], 0, 110, 0.0), 0.15)
        self.assertEqual(_elliptical_signature_score([], 0, None, 0.0), 0.0)
        self.assertAlmostEqual(_elliptical_signature_score(case, 0, 110, 0.08), 0.05)
        for values in ([None] * 30, [None, 0.10, 0.12] * 10):
            rows = [_v18(i, dyn=value) for i, value in enumerate(values)]
            result = _score_window(rows, {}, {}, 62.0)
            self.assertTrue(math.isfinite(result[1]))

    def test_step_provenance_switch_does_not_fabricate_step_rate(self):
        rows = [
            _v18(t, steps=500 + t, sw_override=0) for t in range(10)
        ] + [
            _v18(10 + t, steps=5 + t, sw_override=0x10) for t in range(10)
        ]
        spm = _provenance_step_rate_spm(rows)
        self.assertAlmostEqual(spm, 60.0, delta=1.0)

    def test_onset_backscan_counts_missing_seconds_without_losing_brief_pause(self):
        t = 10_000

        def row(unix, active=False):
            steps = min(358, max(0, unix - t) * 2)
            return _v18(unix, hr=120 if active else 62, dyn=0.14 if active else 0.01,
                        steps=steps, gait=1 if active else 0)

        bout_and_tail = [row(u, True) for u in range(t, t + 180)] + [
            row(u) for u in range(t + 180, t + 360)
        ]
        prefix = [row(u) for u in range(t - 54, t - 40)] + [row(t - 40, True)]
        for name, prelude, start, confirmation in (
            ("missing", prefix, t, t + 74),
            ("quiet", prefix + [row(u) for u in range(t - 39, t)], t, t + 65),
            ("short pause", [row(t - 5, True)] + [row(u) for u in range(t - 4, t)], t - 5, t + 69),
        ):
            with self.subTest(name=name):
                result = detect_continuous_workouts(prelude + bout_and_tail)
                self.assertEqual(len(result), 1)
                self.assertEqual((result[0].start_unix, result[0].end_unix,
                                  result[0].confirmed_unix, result[0].sport),
                                 (start, t + 179, confirmation, SportKind.WALKING))

    def test_daily_micro_burst_rejected_and_pause_resume_preserved(self):
        # 60s daily burst surrounded by rest must yield 0 sessions
        burst = [_v18(t, hr=62, dyn=0.01) for t in range(120)] + [
            _v18(120 + t, hr=95, dyn=0.14, steps=t * 2, gait=1) for t in range(60)
        ] + [_v18(180 + t, hr=64, dyn=0.01) for t in range(180)]
        self.assertEqual(detect_continuous_workouts(burst, resting_hr=62.0), [])

        # Walk (180s) -> 60s pause (stop light) -> Walk (180s) stays one continuous session with paused_seconds == 60
        stream = []
        steps = 0
        for t in range(180):
            if t % 2 == 0:
                steps += 3
            stream.append(_v18(1000 + t, hr=118, dyn=0.14, steps=steps, gait=1))
        for t in range(60):
            stream.append(_v18(1180 + t, hr=82, dyn=0.01, steps=steps, gait=0))
        for t in range(180):
            if t % 2 == 0:
                steps += 3
            stream.append(_v18(1240 + t, hr=122, dyn=0.14, steps=steps, gait=1))
        for t in range(180):
            stream.append(_v18(1420 + t, hr=62, dyn=0.01, steps=steps, gait=0))

        sessions = detect_continuous_workouts(
            stream,
            [R21SecondSummary(unix=1000 + t, accel_rms_g=(0.14 if t < 180 or 240 <= t < 420 else 0.01), gyro_rms_dps=30.0) for t in range(600)],
            resting_hr=62.0,
        )
        self.assertEqual(len(sessions), 1)
        self.assertEqual(sessions[0].sport, SportKind.WALKING)
        self.assertGreaterEqual(sessions[0].paused_seconds, 60)
        self.assertEqual(sessions[0].provenance, MotionSourceProvenance.R21_PRIMARY)

    def test_multi_sport_discrimination_and_r22_fallback(self):
        # Cycling with R22 Tag-6 fallback (no R21)
        xs = tuple([0] * 25)
        ys = tuple([0] * 25)
        zs = tuple(4096 if i % 2 == 0 else 4424 for i in range(25))  # 0.08g jerk
        tag6 = V22Tag6WireFields(0, 0, (xs, ys, zs), (2, 1, 2), 0, 0, b"\x00\x00")
        tag6_map = {2000 + t: tag6 for t in range(210)}
        cyc = [_v18(2000 + t, hr=135, dyn=0.08, steps=10, gait=0, spectral_bin=120) for t in range(210)]
        sessions = detect_continuous_workouts(cyc, r22_tag6_by_unix=tag6_map, resting_hr=60.0)
        self.assertEqual(len(sessions), 1)
        self.assertEqual(sessions[0].sport, SportKind.INDOOR_CYCLING)
        self.assertEqual(sessions[0].provenance, MotionSourceProvenance.R22_TAG6_FALLBACK)

        # Outdoor cycling with road gyro / micro-burst vibration (steady handlebars, higher burstiness)
        out_cyc = [_v18(2500 + t, hr=138, dyn=(0.11 if t % 5 == 0 else 0.065), gx=0.10, gz=0.99, steps=10, gait=0, spectral_bin=120) for t in range(180)]
        out_r21 = [R21SecondSummary(unix=2500 + t, accel_rms_g=0.09, gyro_rms_dps=32.0) for t in range(180)]
        out_s = detect_continuous_workouts(out_cyc, out_r21, resting_hr=60.0)
        self.assertEqual(len(out_s), 1)
        self.assertEqual(out_s[0].sport, SportKind.OUTDOOR_CYCLING)

        # Running vs Rowing with R21
        run_v18 = [_v18(3000 + t, hr=160, dyn=0.35, steps=t * 3, gait=2) for t in range(180)]
        run_r21 = [R21SecondSummary(unix=3000 + t, accel_rms_g=0.35, gyro_rms_dps=110.0) for t in range(180)]
        run_s = detect_continuous_workouts(run_v18, run_r21, resting_hr=60.0)
        self.assertEqual(run_s[0].sport, SportKind.RUNNING)

        row_tag6 = V22Tag6WireFields(0, 0, (xs, ys, zs), (14, 4, 2), 0, 0, b"\x00\x00")
        row_v18 = [_v18(4000 + t, hr=138, dyn=0.16, steps=5, gait=0, spectral_bin=38) for t in range(180)]
        row_r21 = [R21SecondSummary(unix=4000 + t, accel_rms_g=0.18, gyro_rms_dps=65.0) for t in range(180)]
        row_s = detect_continuous_workouts(row_v18, row_r21, {4000 + t: row_tag6 for t in range(180)}, resting_hr=60.0)
        self.assertEqual(row_s[0].sport, SportKind.ROWING)

    def test_gym_exercise_classification_sets_rest_and_rep_counting(self):
        # Verify distinct exercises: Shoulder Press, Bench Press, Bicep Curl, Squat, and Unknown rest
        sp = _synth_gym_wave(20, 50.0, 0.4, 0.15, 0.90, 0.25, 0.05, 0.55, 0.05, 22.0)
        bp = _synth_gym_wave(20, 50.0, 0.4, 0.15, 0.20, 0.92, 0.05, 0.05, 0.55, 22.0)
        bc = _synth_gym_wave(20, 50.0, 0.4, 0.18, 0.55, 0.72, 0.05, 0.25, 0.25, 130.0)
        sq = _synth_gym_wave(20, 50.0, 0.4, 0.20, 0.92, 0.20, 0.04, 0.30, 0.10, 8.0)

        self.assertEqual(classify_exercise_window(*sp)[0], ExerciseKind.SHOULDER_PRESS)
        self.assertEqual(classify_exercise_window(*bp)[0], ExerciseKind.BENCH_PRESS)
        self.assertEqual(classify_exercise_window(*bc)[0], ExerciseKind.BICEP_CURL)
        self.assertEqual(classify_exercise_window(*sq)[0], ExerciseKind.SQUAT)

        # Verify remaining 8 of 12 exercises + partial-rep rejection + superset transition split
        cp = _synth_gym_wave(15, 50.0, 0.4, 0.25, 0.85, 0.35, 0.05, 0.05, 0.55, 22.0)
        te = _synth_gym_wave(15, 50.0, 0.4, 0.14, 0.80, 0.48, 0.08, 0.55, 0.20, 95.0)
        dl = _synth_gym_wave(15, 50.0, 0.4, 0.22, 0.88, 0.38, 0.05, 0.42, 0.26, 8.0)
        lg = _synth_gym_wave(15, 50.0, 0.4, 0.16, 0.95, 0.18, 0.24, 0.48, 0.06, 10.0)
        dr = _synth_gym_wave(15, 50.0, 0.4, 0.36, 0.68, 0.62, 0.45, 0.24, 0.18, 34.0)
        lr = _synth_gym_wave(15, 50.0, 0.4, 0.76, 0.54, 0.28, 0.55, 0.22, 0.08, 66.0)
        pu = _synth_gym_wave(15, 50.0, 0.4, 0.58, 0.18, 0.78, 0.08, 0.08, 0.48, 4.0)
        pl = _synth_gym_wave(15, 50.0, 0.4, 0.36, 0.90, 0.22, 0.12, 0.48, 0.08, 30.0)
        self.assertEqual(classify_exercise_window(*cp)[0], ExerciseKind.CHEST_PRESS)
        self.assertEqual(classify_exercise_window(*te)[0], ExerciseKind.TRICEP_EXTENSION)
        self.assertEqual(classify_exercise_window(*dl)[0], ExerciseKind.DEADLIFT)
        self.assertEqual(classify_exercise_window(*lg)[0], ExerciseKind.LUNGE)
        self.assertEqual(classify_exercise_window(*dr)[0], ExerciseKind.DUMBBELL_ROW)
        self.assertEqual(classify_exercise_window(*lr)[0], ExerciseKind.LATERAL_RAISE)
        self.assertEqual(classify_exercise_window(*pu)[0], ExerciseKind.PUSH_UP)
        self.assertEqual(classify_exercise_window(*pl)[0], ExerciseKind.PULL_UP)

        # Partial reps (<45% ROM) following full reps must be rejected
        full_w = _synth_gym_wave(12.5, 50.0, 0.4, 0.15, 0.90, 0.25, 0.05, 0.55, 0.05, 22.0)
        half_w = _synth_gym_wave(5.0, 50.0, 0.4, 0.15, 0.90, 0.25, 0.02, 0.15, 0.02, 8.0)
        part_sum = analyze_gym_session(full_w[0] + half_w[0], full_w[1] + half_w[1], full_w[2] + half_w[2],
                                       full_w[3] + half_w[3], full_w[4] + half_w[4], full_w[5] + half_w[5], sample_rate_hz=50.0)
        self.assertGreaterEqual(part_sum.sets[0].partial_reps_rejected, 1)
        self.assertAlmostEqual(part_sum.sets[0].rep_count, 5, delta=1)

        # Superset exercise transition with zero rest splits into 2 sets
        sup = analyze_gym_session(bp[0] + lr[0], bp[1] + lr[1], bp[2] + lr[2], bp[3] + lr[3], bp[4] + lr[4], bp[5] + lr[5], sample_rate_hz=50.0)
        self.assertEqual(len(sup.sets), 2)
        self.assertEqual(sup.sets[0].exercise, ExerciseKind.BENCH_PRESS)
        self.assertEqual(sup.sets[1].exercise, ExerciseKind.LATERAL_RAISE)

        quiet = _synth_gym_wave(15, 50.0, 0.4, 0.0, 0.0, 1.0, 0.005, 0.005, 0.005, 1.0)
        self.assertEqual(classify_exercise_window(*quiet)[0], ExerciseKind.UNKNOWN)

        # Two 6-rep Shoulder Press sets separated by 12s rest
        set_ax, set_ay, set_az, set_gx, set_gy, set_gz = _synth_gym_wave(15.0, 50.0, 0.4, 0.15, 0.90, 0.25, 0.05, 0.55, 0.05, 22.0)
        rest_ax, rest_ay, rest_az, rest_gx, rest_gy, rest_gz = _synth_gym_wave(15.0, 50.0, 0.4, 0.0, 0.0, 1.0, 0.004, 0.004, 0.004, 0.5)
        ax = set_ax + rest_ax + set_ax
        ay = set_ay + rest_ay + set_ay
        az = set_az + rest_az + set_az
        gx = set_gx + rest_gx + set_gx
        gy = set_gy + rest_gy + set_gy
        gz = set_gz + rest_gz + set_gz

        summary = analyze_gym_session(ax, ay, az, gx, gy, gz, sample_rate_hz=50.0)
        self.assertEqual(len(summary.sets), 2)
        self.assertEqual(len(summary.rests), 1)
        self.assertGreaterEqual(summary.rests[0].duration_seconds, 10.0)
        self.assertEqual(summary.sets[0].exercise, ExerciseKind.SHOULDER_PRESS)
        self.assertAlmostEqual(summary.total_reps, 12, delta=2)

    def test_sensor_quality_flags_motion_contaminated_optical(self):
        rows = [
            _v18(100 + i, dyn=0.22, opt_q=80, psnr_a=3, status0=0x1000 if i == 0 else 0)
            for i in range(65)
        ]
        rep = SensorQualityMonitor().assess_samples(rows)
        self.assertEqual(rep.motion_contaminated_optical_seconds, 65)
        self.assertTrue(any("Motion-contaminated optical PPG" in m for m in rep.issues))

    def test_retrospective_boundary_refinement_and_sleep_flip_rejection(self):
        # Warmup 45s before 150s sustained run -> retrospective start should recover onset and set causal confirmed_unix
        stream = []
        steps = 0
        for t in range(300):
            stream.append(_v18(5000 + t, hr=62, dyn=0.01, steps=steps, gait=0))
        for t in range(300, 345):
            steps += 2
            stream.append(_v18(5000 + t, hr=112, dyn=0.11, steps=steps, gait=1))
        for t in range(345, 510):
            steps += 3
            stream.append(_v18(5000 + t, hr=156, dyn=0.34, steps=steps, gait=2))
        for t in range(510, 650):
            stream.append(_v18(5000 + t, hr=64, dyn=0.01, steps=steps, gait=0))
        res = detect_continuous_workouts(stream, resting_hr=62.0)
        self.assertEqual(len(res), 1)
        self.assertLessEqual(res[0].start_unix, 5310)
        self.assertIsNotNone(res[0].confirmed_unix)
        self.assertGreaterEqual(res[0].confirmed_unix, res[0].start_unix)
        self.assertEqual(res[0].detection_latency_s, res[0].confirmed_unix - res[0].start_unix)
        self.assertLessEqual(res[0].detection_latency_s, 120)

        # Brief 210s restless sleep rollover (moderate HR lift < 28, steps < 80, net active < 300s) must not trigger
        t_roll = []
        for t in range(210):
            ox = 0.40 if t % 4 < 2 else -0.40
            t_roll.append(_v18(7000 + t, hr=85, dyn=0.14, steps=10 + (t // 10), gait=0, gx=ox, gz=0.9165))
        self.assertEqual(detect_continuous_workouts(t_roll, resting_hr=63.0), [])

        # Trailing daytime desk baseline (84 bpm for 15 min) + light arm gestures must not trigger a workout
        desk = [_v18(8000 + t, hr=84, dyn=0.04, steps=0, gait=0) for t in range(300)]
        desk += [
            _v18(8300 + t, hr=92, dyn=0.075, steps=0, gait=0, gx=(0.35 if t % 4 < 2 else -0.35), gz=0.93)
            for t in range(240)
        ]
        self.assertEqual(detect_continuous_workouts(desk, resting_hr=62.0), [])

    def test_independent_14d_embedding_and_low_strain_low_power_rejection(self):
        sp = _synth_gym_wave(15, 50.0, 0.4, 0.15, 0.90, 0.25, 0.05, 0.55, 0.05, 22.0)
        emb, dyn_rms, _, _ = embed_motion_window(*sp)
        self.assertEqual(len(emb), 14)
        self.assertAlmostEqual(math.sqrt(sum(v * v for v in emb)), 1.0, places=6)
        self.assertGreater(dyn_rms, 0.1)

        # Chaotic non-periodic spikes scattered equally across axes must be rejected as UNKNOWN
        n = 750
        chaotic_ax = [0.15 + (0.65 if i % 47 == 0 else -0.02) for i in range(n)]
        chaotic_ay = [0.90 + (0.65 if i % 31 == 0 else -0.02) for i in range(n)]
        chaotic_az = [0.25 + (0.65 if i % 59 == 0 else -0.02) for i in range(n)]
        chaotic_gx = [80.0 if i % 29 == 0 else 5.0 for i in range(n)]
        self.assertEqual(classify_exercise_window(chaotic_ax, chaotic_ay, chaotic_az, chaotic_gx, chaotic_gx, chaotic_gx)[0], ExerciseKind.UNKNOWN)

        # Low-strain (<103 bpm) AND low-power (<0.135g) non-IMU daily fidgeting rejects, while vigorous lifting (0.18g) detects
        fidget = [_v18(9000 + t, hr=64, dyn=0.01, steps=0, gait=0) for t in range(180)] + [
            _v18(9180 + t, hr=99, dyn=0.115, steps=t // 15, gait=0, gx=(0.35 if t % 4 < 2 else -0.35), gz=0.93)
            for t in range(360)
        ]
        self.assertEqual(detect_continuous_workouts(fidget, resting_hr=62.0), [])

        lift = [_v18(10000 + t, hr=64, dyn=0.01, steps=0, gait=0) for t in range(180)] + [
            _v18(10180 + t, hr=98, dyn=0.18, steps=t // 12, gait=0, gx=(0.35 if t % 4 < 2 else -0.35), gz=0.93)
            for t in range(360)
        ]
        lift_res = detect_continuous_workouts(lift, resting_hr=62.0)
        self.assertEqual(len(lift_res), 1)
        self.assertEqual(lift_res[0].sport, SportKind.STRENGTH_TRAINING)

    def test_64d_embedding_11ch_rep_window_and_double_bounce_rejection(self):
        sp = _synth_gym_wave(15, 50.0, 0.4, 0.15, 0.90, 0.25, 0.05, 0.55, 0.05, 22.0)
        e64 = embed_motion_window_64d(*sp, sample_rate_hz=50.0)
        self.assertEqual(len(e64), 64)
        self.assertAlmostEqual(math.sqrt(sum(v * v for v in e64)), 1.0, places=6)

        t11 = build_temporal_rep_window_11ch(*sp, sample_rate_hz=50.0)
        self.assertEqual(len(t11), 750)
        self.assertEqual(len(t11[0]), 11)

        # Isometric hold yields 0 repetitions
        iso = _synth_gym_wave(12, 50.0, 0.4, 0.15, 0.90, 0.25, 0.004, 0.004, 0.004, 1.0)
        self.assertEqual(count_reps_causal(*iso, sample_rate_hz=50.0), [])

        # Linear press double-harmonic bounce per rep (sin(wt) + 0.55*sin(2wt)) must NOT count 2x reps!
        hz = 50.0
        n = 750
        w = 2.0 * math.pi * 0.4
        ay_dbl = [0.90 + 0.40 * math.sin(w * (i / hz)) + 0.24 * math.sin(2.0 * w * (i / hz)) for i in range(n)]
        ax_dbl = [0.15] * n
        az_dbl = [0.25] * n
        reps = count_reps_causal(ax_dbl, ay_dbl, az_dbl, [5.0] * n, [2.0] * n, [2.0] * n, sample_rate_hz=hz)
        self.assertLessEqual(abs(len(reps) - 6), 1)

        # Class-conditioned shoulder press retains velocity integration even when rotational gyro > 45 dps
        reps_cc = count_reps_causal(ax_dbl, ay_dbl, az_dbl, [65.0 * math.cos(w * (i / hz)) for i in range(n)], [10.0] * n, [10.0] * n, sample_rate_hz=hz, exercise_hint=ExerciseKind.SHOULDER_PRESS)
        self.assertLessEqual(abs(len(reps_cc) - 6), 1)

        e70 = embed_motion_window_70d(*sp, sample_rate_hz=50.0)
        self.assertEqual(len(e70), 70)
        self.assertAlmostEqual(math.sqrt(sum(v * v for v in e70)), 1.0, places=6)
        sh_ex, sh_conf = classify_shadow_70d(*sp, sample_rate_hz=50.0)
        self.assertEqual(sh_ex, ExerciseKind.SHOULDER_PRESS)
        self.assertGreater(sh_conf, 0.70)
        summ = analyze_gym_session(*sp, sample_rate_hz=50.0)
        self.assertEqual(summ.sets[0].shadow_70d_exercise, ExerciseKind.SHOULDER_PRESS)

    def test_canonical_56d_rotation_invariance_rep_events_and_long_session(self):
        sp = _synth_gym_wave(15, 50.0, 0.4, 0.15, 0.90, 0.25, 0.05, 0.55, 0.05, 22.0)
        e56 = embed_canonical_temporal_56d(*sp, sample_rate_hz=50.0)
        self.assertEqual(len(e56), 56)

        # 90-deg rigid wrist-mount permutation: (x, y, z) -> (z, x, -y) leaves canonical (e_g, e_h1, e_h2) invariants stable
        ax, ay, az, gx, gy, gz = sp
        e56_rot = embed_canonical_temporal_56d(az, ax, [-v for v in ay], gz, gx, [-v for v in gy], sample_rate_hz=50.0)
        # Compare canonical 56-D projection excluding the 3 absolute sensor-frame gravity direction coords feats[1:4]
        dyn_orig = e56[:1] + e56[4:]
        dyn_rot = e56_rot[:1] + e56_rot[4:]
        dot_v = sum(a * b for a, b in zip(dyn_orig, dyn_rot))
        cos_rot = dot_v / (math.sqrt(sum(a * a for a in dyn_orig)) * math.sqrt(sum(b * b for b in dyn_rot)))
        self.assertGreater(cos_rot, 0.995)

        can_ex, can_conf = classify_canonical_shadow_56d(*sp, sample_rate_hz=50.0)
        self.assertEqual(can_ex, ExerciseKind.SHOULDER_PRESS)
        self.assertGreater(can_conf, 0.70)

        # Slow ~4.0s rep cycle (0.25 Hz) exercises ACF lags up to 5.5s & adaptive tau=0.80s
        slow_sp = _synth_gym_wave(24, 50.0, 0.25, 0.15, 0.90, 0.25, 0.05, 0.55, 0.05, 20.0)
        evs = detect_rep_events(*slow_sp, sample_rate_hz=50.0, exercise_hint=ExerciseKind.SHOULDER_PRESS)
        self.assertLessEqual(abs(len(evs) - 6), 1)
        for ev in evs:
            self.assertIsInstance(ev, RepEvent)
            self.assertLessEqual(ev.onset_s, ev.peak_s)
            self.assertLess(ev.peak_s, ev.return_s)
            self.assertLessEqual(ev.return_s, ev.completion_s)
            self.assertGreater(ev.rom, 0.05)

        summ = analyze_gym_session(*sp, sample_rate_hz=50.0)
        self.assertEqual(summ.sets[0].shadow_canonical_exercise, ExerciseKind.SHOULDER_PRESS)
        self.assertTrue(len(summ.sets[0].rep_events) >= 4)

        # Fit & score helper with clean separation + unknown rejection
        mu, sd, cents = fit_canonical_multi_centroid({"shoulder_press": [e56, e56_rot], "squat": [[0.0] * 56]})
        lbl, sim, _ = score_canonical_multi_centroid(e56, mu, sd, cents, reject_sim=0.5, reject_margin=0.05)
        self.assertEqual(lbl, "shoulder_press")
        self.assertGreater(sim, 0.8)

        # Long >8.3h (30,000s) streaming continuity stress check without silent tail truncation
        long_stream = [_v18(100000 + t, hr=62, dyn=0.01, steps=0, gait=0) for t in range(29000)]
        steps = 0
        for t in range(29000, 29700):
            steps += 2
            long_stream.append(_v18(100000 + t, hr=132, dyn=0.22, steps=steps, gait=1))
        for t in range(29700, 30000):
            long_stream.append(_v18(100000 + t, hr=64, dyn=0.01, steps=steps, gait=0))
        long_res = detect_continuous_workouts(long_stream, resting_hr=62.0)
        self.assertEqual(len(long_res), 1)
        self.assertGreaterEqual(long_res[0].end_unix, 129650)

    def test_phase_105_130_hierarchical_62d_65d_mixed_hiit_and_alternating_curls(self):
        sp = _synth_gym_wave(15, 50.0, 0.4, 0.15, 0.90, 0.25, 0.05, 0.55, 0.05, 22.0)
        e62 = embed_canonical_hierarchical_62d(*sp, sample_rate_hz=50.0)
        e65 = embed_hybrid_65d(*sp, sample_rate_hz=50.0)
        self.assertEqual(len(e62), 62)
        self.assertEqual(len(e65), 65)

        # Left/Right wrist mirror (-ax, ay, az, gx, -gy, -gz) is strictly coordinate-free in 62-D
        ax, ay, az, gx, gy, gz = sp
        e62_mir = embed_canonical_hierarchical_62d([-v for v in ax], ay, az, gx, [-v for v in gy], [-v for v in gz], sample_rate_hz=50.0)
        cos_mir = sum(a * b for a, b in zip(e62, e62_mir)) / (
            math.sqrt(sum(a * a for a in e62)) * math.sqrt(sum(b * b for b in e62_mir))
        )
        self.assertGreater(cos_mir, 0.995)

        fam, ex_h, hconf = classify_hierarchical_shadow_65d(*sp, sample_rate_hz=50.0)
        self.assertEqual(fam, ExerciseFamily.PRESS)
        self.assertEqual(ex_h, ExerciseKind.SHOULDER_PRESS)
        self.assertEqual(exercise_family(ExerciseKind.SHOULDER_PRESS), ExerciseFamily.PRESS)
        self.assertGreater(hconf, 0.70)

        summ = analyze_gym_session(*sp, sample_rate_hz=50.0)
        self.assertEqual(summ.sets[0].shadow_family, ExerciseFamily.PRESS)
        self.assertEqual(summ.sets[0].shadow_hierarchical_exercise, ExerciseKind.SHOULDER_PRESS)
        for ev in summ.sets[0].rep_events:
            self.assertGreaterEqual(ev.concentric_s, 0.0)
            self.assertGreaterEqual(ev.eccentric_s, 0.0)

        # Mixed conditioning / HIIT continuous session detection + sedentary low-dyn non-step rejection
        hiit_stream = []
        r21_hiit = []
        steps = 0
        for t in range(180):
            hiit_stream.append(_v18(50000 + t, hr=62, dyn=0.01, steps=0, gait=0))
        for t in range(180, 420):
            steps += (1 if t % 2 == 0 else 2)
            dyn = 0.34 if (t % 6 < 3) else 0.14
            ox = 0.45 if (t % 4 < 2) else -0.45
            hiit_stream.append(_v18(50000 + t, hr=156, dyn=dyn, steps=steps, gait=0, gx=ox, gz=0.89))
            r21_hiit.append(R21SecondSummary(unix=50000 + t, accel_rms_g=0.25, gyro_rms_dps=75.0))
        hiit_res = detect_continuous_workouts(hiit_stream, r21_hiit, resting_hr=62.0)
        self.assertEqual(len(hiit_res), 1)
        self.assertEqual(hiit_res[0].sport, SportKind.MIXED_HIIT)

        # Non-IMU sedentary artifact (dyn < 0.115g, steps < 20, HR < 118) must be rejected
        sed_stream = [_v18(60000 + t, hr=62, dyn=0.01, steps=0, gait=0) for t in range(180)] + [
            _v18(60180 + t, hr=108, dyn=0.089, steps=0, gait=0, gx=(0.35 if t % 4 < 2 else -0.35), gz=0.93)
            for t in range(420)
        ]
        self.assertEqual(detect_continuous_workouts(sed_stream, resting_hr=62.0), [])

    def test_fisher_centroid_cardinality_determinism_and_parity(self):
        # Cardinality contract: per-class centroids must be exactly min(n, k_per_class).
        # The legacy stride (n // k) over-produced groups for ragged counts (e.g. n=9, k=4 -> 5).
        import random

        rng = random.Random(11)
        for n in (1, 2, 3, 4, 5, 6, 7, 9, 11, 25):
            samples = {
                "class_a": [[rng.random() for _ in range(8)] for _ in range(n)],
                "class_b": [[rng.random() for _ in range(8)] for _ in range(n)],
            }
            fisher = fit_fisher_centered_multi_centroid(samples, k_per_class=4)
            fisher_cents = fisher[4]
            _, _, canon_cents = fit_canonical_multi_centroid(samples, k_per_class=4)
            for cents in (fisher_cents, canon_cents):
                self.assertEqual(sorted(cents.keys()), ["class_a", "class_b"])
                for cls, subs in cents.items():
                    self.assertEqual(len(subs), min(n, 4), f"n={n} cls={cls}")
            # Every fitted value must remain exact across input class insertion orders.
            reverse_order = dict(reversed(tuple(samples.items())))
            self.assertEqual(fit_fisher_centered_multi_centroid(reverse_order, k_per_class=4), fisher)
        # Production parity: n == k_per_class must match the exact-stride grouping
        n = 4
        samples = {
            "class_a": [[rng.random() for _ in range(8)] for _ in range(n)],
            "class_b": [[rng.random() for _ in range(8)] for _ in range(n)],
        }
        _, _, canon_cents = fit_canonical_multi_centroid(samples, k_per_class=4)
        for cls, subs in canon_cents.items():
            self.assertEqual(len(subs), 4)
            for vec in subs:
                self.assertAlmostEqual(sum(x * x for x in vec) ** 0.5, 1.0, places=9)

    def test_fisher_centered_65d_fast_14s_reps_and_observed_vs_alternating_counts(self):
        # Fisher-centered centroid handles dead zero-variance axes (accel-only) & removes hubness cleanly
        sp = _synth_gym_wave(15, 50.0, 0.4, 0.15, 0.90, 0.25, 0.05, 0.55, 0.05, 22.0)
        ch = _synth_gym_wave(15, 50.0, 0.4, 0.25, 0.85, 0.35, 0.05, 0.05, 0.55, 22.0)
        e_sp = embed_hybrid_65d(sp[0], sp[1], sp[2], sample_rate_hz=50.0)
        e_ch = embed_hybrid_65d(ch[0], ch[1], ch[2], sample_rate_hz=50.0)
        mu, sd, fw, w_g, cents = fit_fisher_centered_multi_centroid(
            {"shoulder_press": [e_sp, e_sp], "chest_press": [e_ch, e_ch]}
        )
        # Gyro features (0.0 across accel-only sets) receive fw == 0.0 without NaN
        self.assertEqual(fw[25], 0.0)
        lbl, _, _ = score_fisher_centered_multi_centroid(e_sp, mu, sd, fw, w_g, cents, reject_sim=0.1, reject_margin=0.01)
        self.assertEqual(lbl, "shoulder_press")

        # Fast 1.4s (~0.71 Hz) push-press cadence must NOT be halved by the <1.6s bounce octave guard
        fast_sp = _synth_gym_wave(14, 50.0, 0.71, 0.15, 0.90, 0.25, 0.05, 0.55, 0.05, 22.0)
        fast_evs = detect_rep_events(*fast_sp, sample_rate_hz=50.0, exercise_hint=ExerciseKind.SHOULDER_PRESS)
        self.assertGreaterEqual(len(fast_evs), 8)

        # Alternating curl pattern: 5 physical single-arm pulses separated by 1.6s resting dwells (observed=5, inferred=10)
        hz = 50.0
        n = 900  # 18s = 5 alternating 1.6s curls + 2.0s rest dwell between each left/right cycle
        ax_a, ay_a, az_a, gx_a, gy_a, gz_a = [], [], [], [], [], []
        for i in range(n):
            t = i / hz
            phase = t % 3.6
            if 0.2 <= phase <= 1.6:
                s = math.sin(math.pi * (phase - 0.2) / 1.4)
                c = math.cos(math.pi * (phase - 0.2) / 1.4)
                ax_a.append(0.18 + 0.05 * s)
                ay_a.append(0.55 + 0.28 * s)
                az_a.append(0.72 + 0.28 * s)
                gx_a.append(135.0 * c)
                gy_a.append(40.0 * s)
                gz_a.append(25.0 * c)
            else:
                ax_a.append(0.18)
                ay_a.append(0.55)
                az_a.append(0.72)
                gx_a.append(0.0)
                gy_a.append(0.0)
                gz_a.append(0.0)
        alt_summ = analyze_gym_session(ax_a, ay_a, az_a, gx_a, gy_a, gz_a, sample_rate_hz=hz)
        self.assertEqual(len(alt_summ.sets), 1)
        seg = alt_summ.sets[0]
        self.assertEqual(seg.observed_single_wrist_reps, seg.rep_count)
        self.assertLessEqual(abs(seg.observed_single_wrist_reps - 5), 1)
        self.assertTrue(seg.unilateral_alternating)
        self.assertEqual(seg.inferred_alternating_total_reps, 2 * seg.observed_single_wrist_reps)

    def test_phase_161_78d_81d_ood_repv2_and_continuous_resilience(self):
        # 1. 78-D coordinate-free mirror/cross-wrist invariance & 81-D + OOD z-radius rejection
        sp = _synth_gym_wave(15, 50.0, 0.35, 0.15, 0.90, 0.25, 0.05, 0.55, 0.05, 22.0)
        ch = _synth_gym_wave(15, 50.0, 0.45, 0.25, 0.85, 0.35, 0.05, 0.05, 0.55, 22.0)
        e78 = embed_canonical_hierarchical_78d(sp[0], sp[1], sp[2], sp[3], sp[4], sp[5], sample_rate_hz=50.0)
        e78_mir = embed_canonical_hierarchical_78d(
            [-x for x in sp[0]], sp[1], sp[2], sp[3], [-y for y in sp[4]], [-z for z in sp[5]], sample_rate_hz=50.0
        )
        self.assertEqual(len(e78), 78)
        cos_mir = sum(a * b for a, b in zip(e78, e78_mir)) / (
            math.sqrt(sum(a * a for a in e78)) * math.sqrt(sum(b * b for b in e78_mir))
        )
        self.assertGreater(cos_mir, 0.99)

        e81_sp = embed_hybrid_81d(sp[0], sp[1], sp[2], sp[3], sp[4], sp[5], sample_rate_hz=50.0)
        e81_ch = embed_hybrid_81d(ch[0], ch[1], ch[2], ch[3], ch[4], ch[5], sample_rate_hz=50.0)
        self.assertEqual(len(e81_sp), 81)
        mu, sd, fw, w_g, cents = fit_fisher_centered_multi_centroid(
            {"shoulder_press": [e81_sp, e81_sp], "chest_press": [e81_ch, e81_ch]}
        )
        in_lbl, _, _ = score_fisher_centered_multi_centroid(e81_sp, mu, sd, fw, w_g, cents, reject_sim=0.1, reject_margin=0.01, max_z_radius=3.0)
        self.assertEqual(in_lbl, "shoulder_press")
        # Extreme OOD impact jump (10x dynamic amplitude) must be rejected by z-radius gate
        jump = _synth_gym_wave(10, 50.0, 1.5, 0.1, 0.9, 0.1, 1.2, 2.8, 1.2, 220.0)
        e81_jump = embed_hybrid_81d(*jump, sample_rate_hz=50.0)
        ood_lbl, _, _ = score_fisher_centered_multi_centroid(e81_jump, mu, sd, fw, w_g, cents, reject_sim=-1.0, reject_margin=-1.0, max_z_radius=3.0)
        self.assertIsNone(ood_lbl)

        # 2. RepV2 unrack outlier ROM cap: 1 huge initial unrack spike + 5 normal squat reps must NOT reject the 5 reps
        hz = 50.0
        n_rep = 900  # 18s
        ax_s, ay_s, az_s = [], [], []
        for i in range(n_rep):
            t = i / hz
            base_y = 1.0
            if 0.4 <= t <= 1.2:
                base_y += 2.2 * math.sin(math.pi * (t - 0.4) / 0.8)
            elif 3.0 <= t <= 17.0:
                ph = (t - 3.0) % 2.8
                if ph <= 2.4:
                    base_y += 0.42 * math.sin(2.0 * math.pi * ph / 2.4)
            ax_s.append(0.10)
            ay_s.append(base_y)
            az_s.append(0.12)
        squat_evs = detect_rep_events(ax_s, ay_s, az_s, sample_rate_hz=hz, exercise_hint=ExerciseKind.SQUAT)
        self.assertGreaterEqual(len(squat_evs), 4)

        # 3. Continuous missing-gyro Elliptical & mid-workout step provenance switch (no dropped step_delta)
        ellip_v18 = [_v18(70000 + t, hr=64, dyn=0.01, steps=100, gait=0) for t in range(180)] + [
            _v18(
                70180 + t,
                hr=136,
                dyn=0.17,
                steps=(100 + 2 * t if t < 150 else (t - 150) * 2),
                gait=0,
                sw_override=(0 if t < 150 else 0x10),
                spectral_bin=160,
            )
            for t in range(240)
        ]
        # No R21 gyro provided -> R22/V18 missing-gyro fallback still recognizes Elliptical & sums both step epochs!
        ellip_res = detect_continuous_workouts(ellip_v18, resting_hr=64.0)
        self.assertEqual(len(ellip_res), 1)
        self.assertEqual(ellip_res[0].sport, SportKind.ELLIPTICAL)
        self.assertGreaterEqual(ellip_res[0].step_delta, 300)

        # Missing-gyro Rowing (Tag-6 zc_x > zc_z + spectral 34 cpm, no R21 gyro)
        row_v18 = [_v18(80000 + t, hr=62, dyn=0.01, steps=0, gait=0) for t in range(180)] + [
            _v18(80180 + t, hr=140, dyn=0.18, steps=0, gait=0, spectral_bin=34)
            for t in range(210)
        ]
        zs_row = tuple(4096 + (380 if i % 2 == 0 else -380) for i in range(25))
        t6_row = {
            80180 + t: V22Tag6WireFields(0, 0, ((0,) * 25, (0,) * 25, zs_row), (14, 2, 2), 0, 0, b"\x00\x00")
            for t in range(210)
        }
        row_res = detect_continuous_workouts(row_v18, (), t6_row, resting_hr=62.0)
        self.assertEqual(len(row_res), 1)
        self.assertEqual(row_res[0].sport, SportKind.ROWING)

        # 4. Off-axis >8x unrack spike must not override clean dominant squat axis when hint=SQUAT
        ax_off, ay_off, az_off = [], [], []
        for i in range(n_rep):
            t = i / hz
            vx = 2.6 * math.sin(math.pi * (t - 0.3) / 0.9) if 0.3 <= t <= 1.2 else 0.05
            vy = 1.0 + (0.45 * math.sin(2.0 * math.pi * ((t - 3.0) % 2.8) / 2.4) if (3.0 <= t <= 17.0 and ((t - 3.0) % 2.8) <= 2.4) else 0.0)
            ax_off.append(vx)
            ay_off.append(vy)
            az_off.append(0.10)
        off_evs = detect_rep_events(ax_off, ay_off, az_off, sample_rate_hz=hz, exercise_hint=ExerciseKind.SQUAT)
        self.assertGreaterEqual(len(off_evs), 4)

        # 5. Rotational linear-only outlier gate: rotational exercises (e.g. Lateral Raise) must
        #    not switch dom_k on >8x off-axis linear transients when unfiltered accel is used.
        ax_rot, ay_rot, az_rot = [], [], []
        for i in range(n_rep):
            t = i / hz
            vx = 0.18 * math.sin(2.0 * math.pi * 2.6 * t)
            if 0.3 <= t <= 0.7:
                vy = 1.0 + 2.8 * math.sin(math.pi * (t - 0.3) / 0.4)
            elif 3.0 <= t <= 17.0 and ((t - 3.0) % 2.8) <= 2.4:
                vy = 1.0 + 0.55 * math.sin(2.0 * math.pi * ((t - 3.0) % 2.8) / 2.4)
            else:
                vy = 1.0
            ax_rot.append(vx)
            ay_rot.append(vy)
            az_rot.append(0.05)
        rot_evs = detect_rep_events(ax_rot, ay_rot, az_rot, sample_rate_hz=hz, exercise_hint=ExerciseKind.LATERAL_RAISE)
        self.assertGreaterEqual(len(rot_evs), 5)
        self.assertLessEqual(len(rot_evs), 8)

    def test_lazy_hr_baseline_matches_eager_bit_for_bit(self) -> None:
        from whoop.continuous_activity_intelligence import _rolling_baselines

        for gap in (1, 3):
            stream = []
            steps = 0
            for i in range(1100):
                active = i >= 650
                if active:
                    steps += 2 * gap
                stream.append(
                    _v18(
                        1000 + i * gap,
                        hr=142 if active else 60 + (i % 25),
                        dyn=0.35 if active else 0.01,
                        steps=steps,
                        gait=2 if active else 0,
                    )
                )
            eager = _rolling_baselines(stream)
            lo_b = hi_b = 0
            for idx in range(0, len(stream), 15):
                su = stream[idx].unix
                while lo_b < idx and stream[lo_b].unix < su - 900:
                    lo_b += 1
                while hi_b < idx and stream[hi_b].unix <= su - 180:
                    hi_b += 1
                hrs_b = [float(x.heart_rate) for x in stream[lo_b:hi_b] if 35 <= x.heart_rate <= 220]
                lazy_med = statistics.median(hrs_b) if len(hrs_b) >= 30 else None
                self.assertEqual(lazy_med, eager[idx])
            workouts = detect_continuous_workouts(stream)
            if gap == 1:
                self.assertGreaterEqual(len(workouts), 1)

    def test_cp25_adjacent_superset_one_to_one_rep_ownership_and_jitter(self) -> None:
        from unittest.mock import patch
        import whoop.gym_exercise_intelligence as gei

        ax = [float(i) for i in range(900)]
        zeros = [0.0] * 900

        # Reproduce & assert unique ownership on CP25 Case A ([1,2,3,4,5,6]) and Case B ([1,2.5,4,5,6,7])
        for ts_list, exp_a, exp_b in [
            ([1.0, 2.0, 3.0, 4.0, 5.0, 6.0], [1.0, 2.0, 3.0], [4.0, 5.0, 6.0]),
            ([1.0, 2.5, 4.0, 5.0, 6.0, 7.0], [1.0, 2.5, 4.0], [5.0, 6.0, 7.0]),
        ]:
            lbls = (
                [(ExerciseKind.BENCH_PRESS, 0.95)] * 3
                + [(ExerciseKind.SQUAT, 0.95)] * 3
                + [(ExerciseKind.BENCH_PRESS, 0.95), (ExerciseKind.SQUAT, 0.95)]
            )

            def fake_det(sx, *args, _ts=ts_list, **kwargs):
                base = sx[0] / 100.0
                locs = [t - base for t in _ts if -0.1 <= t - base <= len(sx) / 100.0 + 0.1]
                evs = [
                    RepEvent(
                        onset_s=max(0.0, t - 0.3),
                        peak_s=max(0.0, t - 0.15),
                        return_s=t,
                        completion_s=t,
                        rom=1.0,
                        confidence=0.95,
                    )
                    for t in locs
                ]
                return locs, 0, evs

            with patch.object(gei, "_count_reps_detailed", return_value=(ts_list, 0)), \
                 patch.object(gei, "_detect_rep_events_internal", side_effect=fake_det), \
                 patch.object(gei, "classify_exercise_window", side_effect=lbls), \
                 patch.object(gei, "classify_shadow_70d", return_value=(ExerciseKind.UNKNOWN, 0.0)), \
                 patch.object(gei, "classify_canonical_shadow_56d", return_value=(ExerciseKind.UNKNOWN, 0.0)), \
                 patch.object(gei, "classify_hierarchical_shadow_65d", return_value=(ExerciseFamily.UNKNOWN, ExerciseKind.UNKNOWN, 0.0)):
                res = gei.analyze_gym_session(ax, zeros, zeros, sample_rate_hz=100.0)
            self.assertEqual(len(res.sets), 2)
            self.assertEqual(res.total_reps, 6)
            self.assertEqual([s.rep_count for s in res.sets], [3, 3])
            self.assertEqual([round(ev.return_s, 2) for ev in res.sets[0].rep_events], exp_a)
            self.assertEqual([round(ev.return_s, 2) for ev in res.sets[1].rep_events], exp_b)

        # Cross-boundary jitter (<0.35s apart across split midpoint) must reconcile one-to-one without double-counting
        lbls_j = (
            [(ExerciseKind.BENCH_PRESS, 0.95)] * 3
            + [(ExerciseKind.SQUAT, 0.95)] * 3
            + [(ExerciseKind.BENCH_PRESS, 0.95), (ExerciseKind.SQUAT, 0.95)]
        )
        per_set_j = [
            ([1.0, 2.0, 3.0, 3.45], 0),
            ([3.52, 5.0, 6.0], 0),
        ]
        call_j = {"i": 0}

        def fake_det_jitter(sx, *args, **kwargs):
            base = sx[0] / 100.0
            ts_raw, _ = per_set_j[call_j["i"]]
            call_j["i"] += 1
            locs = [t - base for t in ts_raw]
            evs = [
                RepEvent(onset_s=max(0.0, t - 0.3), peak_s=max(0.0, t - 0.15), return_s=t, completion_s=t, rom=1.0, confidence=0.95)
                for t in locs
            ]
            return locs, 0, evs

        with patch.object(gei, "_count_reps_detailed", return_value=([1.0, 2.0, 3.0, 4.0, 5.0, 6.0], 0)), \
             patch.object(gei, "_detect_rep_events_internal", side_effect=fake_det_jitter), \
             patch.object(gei, "classify_exercise_window", side_effect=lbls_j), \
             patch.object(gei, "classify_shadow_70d", return_value=(ExerciseKind.UNKNOWN, 0.0)), \
             patch.object(gei, "classify_canonical_shadow_56d", return_value=(ExerciseKind.UNKNOWN, 0.0)), \
             patch.object(gei, "classify_hierarchical_shadow_65d", return_value=(ExerciseFamily.UNKNOWN, ExerciseKind.UNKNOWN, 0.0)):
            res_j = gei.analyze_gym_session(ax, zeros, zeros, sample_rate_hz=100.0)
        self.assertEqual(len(res_j.sets), 2)
        self.assertEqual(res_j.total_reps, 6)
        self.assertEqual([s.rep_count for s in res_j.sets], [3, 3])
        all_j_returns = [ev.return_s for s in res_j.sets for ev in s.rep_events]
        self.assertEqual(len(all_j_returns), 6)
        for k in range(1, len(all_j_returns)):
            self.assertGreaterEqual(all_j_returns[k] - all_j_returns[k - 1], 0.35)

    def test_cp26_shadow_gym_set_persistence_downward_correction_and_migration(self) -> None:
        import sqlite3
        from whoop.gym_exercise_intelligence import (
            ExerciseSetSegment,
            ensure_shadow_gym_set_table,
            persist_shadow_gym_sets,
            query_shadow_gym_sets,
        )

        conn = sqlite3.connect(":memory:")
        try:
            # Seed a legacy PRIMARY KEY(source, start_unix) table + row and verify non-destructive migration
            conn.execute(
                "CREATE TABLE shadow_gym_set ("
                "source TEXT NOT NULL, start_unix INTEGER NOT NULL, exercise TEXT NOT NULL, payload BLOB NOT NULL, "
                "PRIMARY KEY(source, start_unix)) WITHOUT ROWID"
            )
            legacy_row = ExerciseSetSegment(500.0, 520.0, ExerciseKind.BENCH_PRESS, 7, 0.88, "r21_primary_100hz")
            conn.execute(
                "INSERT INTO shadow_gym_set (source, start_unix, exercise, payload) VALUES (?, ?, ?, ?)",
                ("dev1", 500, "bench_press", '{"startUnix":500,"endUnix":520,"exercise":"bench_press","repCount":7,"confidence":0.88,"source":"r21_primary_100hz"}'.encode("utf-8")),
            )
            ensure_shadow_gym_set_table(conn)
            preserved = query_shadow_gym_sets(conn, "dev1")
            self.assertEqual(len(preserved), 1)
            self.assertEqual(preserved[0].rep_count, legacy_row.rep_count)

            # 1. Near-start distinct exercises (0..2s bench, 3..6s squat) and same-start distinct exercises must coexist
            s_bench0 = ExerciseSetSegment(0.0, 2.0, ExerciseKind.BENCH_PRESS, 4, 0.90, "r21_primary_100hz")
            s_squat3 = ExerciseSetSegment(3.0, 6.0, ExerciseKind.SQUAT, 4, 0.90, "r21_primary_100hz")
            persist_shadow_gym_sets(conn, "dev1", [s_bench0, s_squat3])
            same_a = ExerciseSetSegment(1000.0, 1015.0, ExerciseKind.BENCH_PRESS, 6, 0.91, "r21_primary_100hz")
            same_b = ExerciseSetSegment(1000.0, 1015.0, ExerciseKind.SQUAT, 5, 0.89, "r21_primary_100hz")
            persist_shadow_gym_sets(conn, "dev1", [same_a, same_b])
            rows_near = [r for r in query_shadow_gym_sets(conn, "dev1") if r.start_unix < 10.0 or r.start_unix == 1000.0]
            self.assertEqual(len(rows_near), 4)

            # 2. Higher-confidence downward correction replaces stale inflated count
            persist_shadow_gym_sets(
                conn,
                "dev1",
                [ExerciseSetSegment(0.0, 2.0, ExerciseKind.BENCH_PRESS, 3, 0.99, "r21_primary_100hz")],
            )
            bench_updated = [r for r in query_shadow_gym_sets(conn, "dev1") if r.start_unix == 0.0 and r.exercise == ExerciseKind.BENCH_PRESS][0]
            self.assertEqual(bench_updated.rep_count, 3)

            # 3. Higher-provenance R21 replaces noisy R22 even with lower rep count; R22 replay cannot clobber R21
            persist_shadow_gym_sets(
                conn,
                "dev1",
                [ExerciseSetSegment(2000.0, 2020.0, ExerciseKind.SHOULDER_PRESS, 6, 0.95, "r22_tag6_fallback")],
            )
            persist_shadow_gym_sets(
                conn,
                "dev1",
                [ExerciseSetSegment(2000.0, 2020.0, ExerciseKind.SHOULDER_PRESS, 4, 0.85, "r21_primary_100hz")],
            )
            persist_shadow_gym_sets(
                conn,
                "dev1",
                [ExerciseSetSegment(2000.0, 2020.0, ExerciseKind.SHOULDER_PRESS, 7, 0.99, "r22_tag6_fallback")],
            )
            sp_row = [r for r in query_shadow_gym_sets(conn, "dev1") if r.start_unix == 2000.0][0]
            self.assertEqual(sp_row.rep_count, 4)
            self.assertEqual(sp_row.source, "r21_primary_100hz")

            # 4. Lower-confidence non-authoritative fragment rejected, whereas authoritative=True downward correction succeeds
            persist_shadow_gym_sets(
                conn,
                "dev1",
                [ExerciseSetSegment(2000.0, 2020.0, ExerciseKind.SHOULDER_PRESS, 9, 0.55, "r21_primary_100hz")],
            )
            sp_guarded = [r for r in query_shadow_gym_sets(conn, "dev1") if r.start_unix == 2000.0][0]
            self.assertEqual(sp_guarded.rep_count, 4)

            auth_fix = ExerciseSetSegment(2000.0, 2020.0, ExerciseKind.SHOULDER_PRESS, 3, 0.70, "r21_primary_100hz")
            persist_shadow_gym_sets(conn, "dev1", [auth_fix], authoritative=True)
            persist_shadow_gym_sets(conn, "dev1", [auth_fix], authoritative=True)
            sp_auth = [r for r in query_shadow_gym_sets(conn, "dev1") if r.start_unix == 2000.0][0]
            self.assertEqual(sp_auth.rep_count, 3)

            # 5. Upward refinement still works and legacy row at t=500 remains intact
            persist_shadow_gym_sets(
                conn,
                "dev1",
                [ExerciseSetSegment(500.0, 522.0, ExerciseKind.BENCH_PRESS, 8, 0.94, "r21_primary_100hz")],
            )
            bench_500 = [r for r in query_shadow_gym_sets(conn, "dev1") if r.start_unix == 500.0][0]
            self.assertEqual(bench_500.rep_count, 8)
        finally:
            conn.close()

    def test_cp32_cp33_cp34_migration_same_exercise_overlap_and_composite_pagination(self) -> None:
        import os
        import sqlite3
        import tempfile
        from whoop.gym_exercise_intelligence import (
            ExerciseSetSegment,
            ensure_shadow_gym_set_table,
            persist_shadow_gym_sets,
            query_shadow_gym_sets,
        )

        # CP32: On-disk legacy DB migration completes without SQLITE_LOCKED, preserves history, rolls back atomically, and reopens idempotently
        with tempfile.TemporaryDirectory() as tmpdir:
            db_path = os.path.join(tmpdir, "legacy_shadow.sqlite")
            raw = sqlite3.connect(db_path)
            try:
                raw.execute(
                    "CREATE TABLE shadow_gym_set ("
                    "source TEXT NOT NULL, start_unix INTEGER NOT NULL, exercise TEXT NOT NULL, payload BLOB NOT NULL, "
                    "PRIMARY KEY(source, start_unix)) WITHOUT ROWID"
                )
                raw.execute(
                    "INSERT INTO shadow_gym_set (source, start_unix, exercise, payload) VALUES (?, ?, ?, ?)",
                    (
                        "legacy-dev",
                        400,
                        "bench_press",
                        '{"startUnix":400,"endUnix":418,"exercise":"bench_press","repCount":7,"confidence":0.88,"source":"r21_primary_100hz"}'.encode("utf-8"),
                    ),
                )
                raw.commit()
            finally:
                raw.close()

            reopened = sqlite3.connect(db_path)
            try:
                with reopened:
                    ensure_shadow_gym_set_table(reopened)
                ensure_shadow_gym_set_table(reopened)
                ddl = reopened.execute("SELECT sql FROM sqlite_master WHERE type = 'table' AND name = 'shadow_gym_set'").fetchone()[0]
                self.assertIn("primarykey(source,start_unix,exercise)", ddl.lower().replace(" ", ""))
                rows_leg = query_shadow_gym_sets(reopened, "legacy-dev")
                self.assertEqual(len(rows_leg), 1)
                self.assertEqual(rows_leg[0].rep_count, 7)
            finally:
                reopened.close()

            reopened2 = sqlite3.connect(db_path)
            try:
                ensure_shadow_gym_set_table(reopened2)
                self.assertEqual(len(query_shadow_gym_sets(reopened2, "legacy-dev")), 1)
            finally:
                reopened2.close()

        # CP33: Disjoint same-exercise sets (0-2s and 3-5s bench press) must remain separate in both insertion orders and across replay
        for order_idx, pair in enumerate(
            [
                [
                    ExerciseSetSegment(0.0, 2.0, ExerciseKind.BENCH_PRESS, 3, 0.90, "r21_primary_100hz"),
                    ExerciseSetSegment(3.0, 5.0, ExerciseKind.BENCH_PRESS, 3, 0.90, "r21_primary_100hz"),
                ],
                [
                    ExerciseSetSegment(3.0, 5.0, ExerciseKind.BENCH_PRESS, 3, 0.90, "r21_primary_100hz"),
                    ExerciseSetSegment(0.0, 2.0, ExerciseKind.BENCH_PRESS, 3, 0.90, "r21_primary_100hz"),
                ],
            ]
        ):
            conn = sqlite3.connect(":memory:")
            try:
                src = f"cp33-{order_idx}"
                persist_shadow_gym_sets(conn, src, [pair[0]])
                persist_shadow_gym_sets(conn, src, [pair[1]])
                persist_shadow_gym_sets(conn, src, pair)
                loaded = query_shadow_gym_sets(conn, src)
                self.assertEqual([(r.start_unix, r.end_unix, r.exercise, r.rep_count) for r in loaded], [
                    (0.0, 2.0, ExerciseKind.BENCH_PRESS, 3),
                    (3.0, 5.0, ExerciseKind.BENCH_PRESS, 3),
                ])
            finally:
                conn.close()

        # CP34: Composite keyset pagination with limit=1 preserves all same-start rows with zero skips or duplicates
        conn_p = sqlite3.connect(":memory:")
        try:
            s_curl = ExerciseSetSegment(90.0, 102.0, ExerciseKind.BICEP_CURL, 8, 0.91, "r21_primary_100hz")
            s_bench = ExerciseSetSegment(100.0, 112.0, ExerciseKind.BENCH_PRESS, 5, 0.90, "r21_primary_100hz")
            s_squat = ExerciseSetSegment(100.0, 115.0, ExerciseKind.SQUAT, 6, 0.92, "r21_primary_100hz")
            persist_shadow_gym_sets(conn_p, "cp34", [s_curl, s_bench, s_squat])

            seen: list[tuple[float, ExerciseKind]] = []
            cursor_u: int | None = None
            cursor_ex: ExerciseKind | None = None
            while True:
                page = query_shadow_gym_sets(
                    conn_p, "cp34", limit=1, before_start_unix=cursor_u, before_exercise=cursor_ex
                )
                if not page:
                    break
                self.assertEqual(len(page), 1)
                seen.append((page[0].start_unix, page[0].exercise))
                cursor_u = int(round(page[0].start_unix))
                cursor_ex = page[0].exercise
            self.assertEqual(
                seen,
                [
                    (100.0, ExerciseKind.SQUAT),
                    (100.0, ExerciseKind.BENCH_PRESS),
                    (90.0, ExerciseKind.BICEP_CURL),
                ],
            )
        finally:
            conn_p.close()

    def test_cp36_and_cp37_label_propagation_and_correction_identity(self) -> None:
        from whoop.continuous_activity_intelligence import (
            ContinuousWorkoutSession,
            MotionSourceProvenance,
            merge_user_facing_activities,
            project_continuous_user_facing,
            record_user_correction,
            resolve_user_corrected_activity,
        )

        # CP36: Higher-provenance R21 updates durable V18 walk -> run / workout (shadow gate kept) at identical & changed bounds
        v18_walk = project_continuous_user_facing(
            ContinuousWorkoutSession(
                200_000, 200_600, SportKind.WALKING, 0.90, MotionSourceProvenance.V18_ONLY,
                116.0, 0.14, 1000, 0, 2, None,
            )
        )
        self.assertIsNotNone(v18_walk)
        assert v18_walk is not None
        self.assertEqual(v18_walk.kind, "walk")

        for sport, exp_kind in [
            (SportKind.RUNNING, "run"),
            (SportKind.CYCLING, "workout"),
            (SportKind.ELLIPTICAL, "workout"),
            (SportKind.ROWING, "workout"),
        ]:
            r21_ident = project_continuous_user_facing(
                ContinuousWorkoutSession(
                    200_000, 200_600, sport, 0.84, MotionSourceProvenance.R21_PRIMARY,
                    148.0, 0.25, 1600, 0, 4, None,
                )
            )
            assert r21_ident is not None
            self.assertEqual(r21_ident.kind, exp_kind)
            merged_ident = merge_user_facing_activities([v18_walk], [r21_ident])
            self.assertEqual(len(merged_ident), 1)
            self.assertEqual(merged_ident[0].kind, exp_kind)
            self.assertEqual(merged_ident[0].provenance_rank, 3)

            # Changed overlapping shorter R21 bounds still replace stale V18, while late V18/R22 replay cannot downgrade R21
            r21_shifted = project_continuous_user_facing(
                ContinuousWorkoutSession(
                    200_020, 200_580, sport, 0.84, MotionSourceProvenance.R21_PRIMARY,
                    148.0, 0.25, 1500, 0, 4, None,
                )
            )
            assert r21_shifted is not None
            merged_shifted = merge_user_facing_activities([v18_walk], [r21_shifted])
            self.assertEqual(merged_shifted[0].kind, exp_kind)

            stale_v18 = project_continuous_user_facing(
                ContinuousWorkoutSession(
                    200_000, 200_700, SportKind.WALKING, 0.96, MotionSourceProvenance.V18_ONLY,
                    120.0, 0.16, 1100, 0, 2, None,
                )
            )
            stale_r22 = project_continuous_user_facing(
                ContinuousWorkoutSession(
                    200_000, 200_700, SportKind.CYCLING, 0.96, MotionSourceProvenance.R22_TAG6_FALLBACK,
                    135.0, 0.20, 0, 0, 2, None,
                )
            )
            assert stale_v18 is not None and stale_r22 is not None
            after_stale = merge_user_facing_activities(merged_shifted, [stale_v18, stale_r22])
            self.assertEqual(len(after_stale), 1)
            self.assertEqual(after_stale[0].kind, exp_kind)
            self.assertEqual(after_stale[0].provenance_rank, 3)

            # Deletion tombstone blocks resurrection even from higher-provenance R21
            deleted_res = merge_user_facing_activities([], [r21_ident], deletions=[(200_000, 200_600)])
            self.assertEqual(deleted_res, [])

        # CP37: Deterministic correction resolution — equidistant legacy tie returns None regardless of iteration order,
        # adjacent non-overlapping session never steals correction, shifted same-session preserves V2 correction non-destructively.
        refined = project_continuous_user_facing(
            ContinuousWorkoutSession(130, 430, SportKind.WALKING, 0.85, MotionSourceProvenance.V18_ONLY, 112.0, 0.14, 300, 0, 1, None)
        )
        assert refined is not None
        self.assertIsNone(resolve_user_corrected_activity(refined, [], {"band-100": "walk", "band-160": "run"}))
        self.assertIsNone(resolve_user_corrected_activity(refined, [], {"band-160": "run", "band-100": "walk"}))

        s1 = project_continuous_user_facing(
            ContinuousWorkoutSession(100, 140, SportKind.WALKING, 0.85, MotionSourceProvenance.R21_PRIMARY, 110.0, 0.12, 80, 0, 1, None)
        )
        s2_adj = project_continuous_user_facing(
            ContinuousWorkoutSession(145, 200, SportKind.RUNNING, 0.88, MotionSourceProvenance.R21_PRIMARY, 140.0, 0.28, 120, 0, 2, None)
        )
        assert s1 is not None and s2_adj is not None
        v1_legacy: dict[str, str] = {}
        v2_recs = record_user_correction([], v1_legacy, s1, "cycling", updated_at_unix=1000.0)
        self.assertEqual(resolve_user_corrected_activity(s1, v2_recs, v1_legacy, known_sessions=[s1, s2_adj]), "cycling")
        self.assertIsNone(resolve_user_corrected_activity(s2_adj, v2_recs, v1_legacy, known_sessions=[s1, s2_adj]))

        s_orig = project_continuous_user_facing(
            ContinuousWorkoutSession(1000, 1600, SportKind.WALKING, 0.85, MotionSourceProvenance.V18_ONLY, 115.0, 0.14, 500, 0, 2, None)
        )
        s_shifted = project_continuous_user_facing(
            ContinuousWorkoutSession(1080, 1640, SportKind.RUNNING, 0.89, MotionSourceProvenance.R21_PRIMARY, 142.0, 0.27, 900, 0, 3, None)
        )
        assert s_orig is not None and s_shifted is not None
        v2_recs = record_user_correction(v2_recs, v1_legacy, s_orig, "cycling", updated_at_unix=2000.0)
        self.assertEqual(resolve_user_corrected_activity(s_shifted, v2_recs, v1_legacy, known_sessions=[s_shifted]), "cycling")
        self.assertEqual(v1_legacy["band-1000"], "cycling")

    def test_cp84_to_cp96_gap_isolation_lower_bound_and_tie_determinism(self) -> None:
        from unittest.mock import patch
        import whoop.continuous_activity_intelligence as cai

        def _row(t: int) -> V18Sample:
            return _v18(100_000 + t, hr=110, dyn=0.10, steps=0, gait=0, spectral_bin=123)

        # 1. CP84/CP95: Four 120s blocks separated by 300s gaps must produce 4 independent sessions with 0 bridging
        rows_4x120 = [_row(t) for i in range(4) for t in range(i * 420, i * 420 + 120)]
        imu_4x120 = [R21SecondSummary(r.unix, 0.10, 20.0) for r in rows_4x120]
        res_4 = detect_continuous_workouts(rows_4x120, imu_4x120)
        self.assertEqual(len(res_4), 4)
        self.assertEqual(
            [(s.start_unix - 100_000, s.end_unix - 100_000) for s in res_4],
            [(0, 119), (420, 539), (840, 959), (1260, 1379)],
        )
        self.assertTrue(all(s.paused_seconds == 0 for s in res_4))

        # 2. CP85: Sub-threshold 30s and 60s worn blocks separated by 300s or 3600s gaps must never bridge
        for blk in (30, 60):
            for gap in (300, 3600):
                rows_short = [_row(t) for i in range(4) for t in range(i * (blk + gap), i * (blk + gap) + blk)]
                imu_short = [R21SecondSummary(r.unix, 0.10, 20.0) for r in rows_short]
                self.assertEqual(detect_continuous_workouts(rows_short, imu_short), [])

        # 3. Configurable max_pause_s < win_s (30s): 15s gap with max_pause_s=10s must not bridge across window
        rows_subwin = [_row(t) for t in range(125)] + [_row(t) for t in range(140, 270)]
        imu_subwin = [R21SecondSummary(r.unix, 0.10, 20.0) for r in rows_subwin]
        res_subwin = detect_continuous_workouts(rows_subwin, imu_subwin, max_pause_s=10)
        self.assertEqual(len(res_subwin), 2)
        self.assertLess(res_subwin[0].end_unix, res_subwin[1].start_unix)

        # 4. CP88: Omitted boundary timestamps across stable sport transition yield zero overlap
        for missing in ([], [194], [195], [196], list(range(195, 200)), list(range(195, 210))):
            miss_set = set(missing)
            rows_b = [
                _v18(100_000 + t, hr=110, dyn=(0.17 if t >= 180 else 0.10), steps=(2 * (t - 180) if t >= 180 else 0), gait=0, spectral_bin=123)
                for t in range(480)
                if t not in miss_set
            ]
            imu_b = [R21SecondSummary(r.unix, 0.17 if r.unix >= 100_180 else 0.10, 50.0 if r.unix >= 100_180 else 20.0) for r in rows_b]
            out_b = detect_continuous_workouts(rows_b, imu_b)
            self.assertEqual(len(out_b), 2, f"missing={missing}")
            self.assertLess(out_b[0].end_unix, out_b[1].start_unix, f"overlap for missing={missing}")

        # 5. CP87: Equal-count equal-confidence sport tie resolves deterministically
        tie_rows = [_row(t) for t in range(465)]
        def _tie_score(w, *args):
            i = (w[0].unix - 100_000) // 15
            k = SportKind.ELLIPTICAL if ((i % 2 == 1 and i != 29) or i == 2) else SportKind.INDOOR_CYCLING
            return (k, 0.95, MotionSourceProvenance.R21_PRIMARY, 110.0, 0.10, 0, None)
        with patch.object(cai, "_score_window", side_effect=_tie_score):
            tie_a = detect_continuous_workouts(tie_rows)
            tie_b = detect_continuous_workouts(tie_rows)
        self.assertEqual(len(tie_a), 1)
        self.assertEqual(tie_a, tie_b)
        self.assertEqual(tie_a[0].sport, SportKind.INDOOR_CYCLING)

    def test_r21_boundary_uses_fifth_elapsed_second_without_crossing_gap(self) -> None:
        start = 100_000
        active = [_v18(start + i, hr=110, dyn=0.10, steps=0, gait=0, spectral_bin=123) for i in range(120)]
        imu = [R21SecondSummary(row.unix, 0.10, 20.0) for row in active]
        for gap, expected_end in ((0, 124), (50, 119), (300, 119)):
            quiet = [_v18(start + gap + i, hr=62, dyn=0.01, steps=0, gait=0, spectral_bin=123) for i in range(120, 125)]
            quiet_imu = R21SecondSummary(quiet[-1].unix, 0.01, 2.0)
            workouts = detect_continuous_workouts(active + quiet, imu + [quiet_imu])
            self.assertEqual([(w.start_unix - start, w.end_unix - start) for w in workouts], [(0, expected_end)])

    def test_cp105_post_gap_grid_reset_all_offsets_durations_and_consecutive_gaps(self) -> None:
        def _row(t: int, hr: int = 110, dyn: float = 0.10) -> V18Sample:
            return _v18(100_000 + t, hr=hr, dyn=dyn, steps=0, gait=0, spectral_bin=123)

        # 1. Pre-gap lengths spanning all 15 mod-15 grid offsets (0..14) x post-gap durations 119..150s
        #    must yield exact isolated-session equivalence for every post-gap segment.
        for offset in range(15):
            pre_len = 30 + offset
            pre_rows = [_row(t, hr=62, dyn=0.01) for t in range(pre_len)]
            pre_imu = [R21SecondSummary(r.unix, 0.01, 2.0) for r in pre_rows]
            for dur in range(119, 151):
                seg_start = pre_len + 300
                seg_rows = [_row(seg_start + t) for t in range(dur)]
                seg_imu = [R21SecondSummary(r.unix, 0.10, 20.0) for r in seg_rows]

                combined = detect_continuous_workouts(pre_rows + seg_rows, pre_imu + seg_imu)
                isolated = detect_continuous_workouts(seg_rows, seg_imu)
                if dur == 119:
                    self.assertEqual(isolated, [], f"offset={offset} dur=119 isolated")
                    self.assertEqual(combined, [], f"offset={offset} dur=119 combined")
                else:
                    self.assertEqual(len(isolated), 1, f"offset={offset} dur={dur}")
                    self.assertEqual(combined, isolated, f"mismatch at offset={offset} dur={dur}")

        # 2. Consecutive gaps across short intermediate fragments must still align at offset 0 of final segment
        for mid_len in (1, 5, 14, 15, 29):
            for dur in (119, 120, 125, 134, 135, 150):
                p0 = [_row(t) for t in range(127)]  # 127 % 15 == 7
                p1 = [_row(500 + t, hr=62, dyn=0.01) for t in range(mid_len)]
                p2 = [_row(900 + t, hr=62, dyn=0.01) for t in range(mid_len)]
                seg = [_row(1500 + t) for t in range(dur)]
                all_rows = p0 + p1 + p2 + seg
                all_imu = [R21SecondSummary(r.unix, 0.01 if 500 <= (r.unix - 100_000) < 1400 else 0.10, 2.0 if 500 <= (r.unix - 100_000) < 1400 else 20.0) for r in all_rows]
                combined = detect_continuous_workouts(all_rows, all_imu)
                isolated_p0 = detect_continuous_workouts(p0, [R21SecondSummary(r.unix, 0.10, 20.0) for r in p0])
                isolated_seg = detect_continuous_workouts(seg, [R21SecondSummary(r.unix, 0.10, 20.0) for r in seg])
                self.assertEqual(combined, isolated_p0 + isolated_seg, f"mid_len={mid_len} dur={dur}")

        # 3. Sub-window gap (max_pause_s=10 < 30s) consecutive gaps preserve isolated-session equivalence
        sub_p0 = [_row(t) for t in range(127)]
        sub_frag = [_row(145 + t, hr=62, dyn=0.01) for t in range(7)]
        sub_seg = [_row(170 + t) for t in range(125)]
        sub_imu = [R21SecondSummary(r.unix, 0.01 if 145 <= (r.unix - 100_000) < 160 else 0.10, 20.0) for r in (sub_p0 + sub_frag + sub_seg)]
        self.assertEqual(
            detect_continuous_workouts(sub_p0 + sub_frag + sub_seg, sub_imu, max_pause_s=10),
            detect_continuous_workouts(sub_p0, [R21SecondSummary(r.unix, 0.10, 20.0) for r in sub_p0], max_pause_s=10)
            + detect_continuous_workouts(sub_seg, [R21SecondSummary(r.unix, 0.10, 20.0) for r in sub_seg], max_pause_s=10),
        )

    def test_rowing_stroke_rate_does_not_count_flat_samples_or_gaps(self) -> None:
        def score(values: list[float], stride: int = 1) -> float:
            rows = [R21SecondSummary(unix=90_000 + i * stride, accel_rms_g=value, gyro_rms_dps=55.0)
                    for i, value in enumerate(values)]
            return _rowing_signature_score(rows, None, 0, 0, 0)

        self.assertEqual(score([0.25] * 30), 0.0)
        self.assertEqual(score([0.125, 0.25, 0.375, 0.25] * 8), 0.0)
        self.assertEqual(score([0.125, 0.375] * 15, stride=2), 0.0)
        self.assertAlmostEqual(score([0.125, 0.375] * 15), 0.30)

    def test_batch8_9_rowing_stroke_rate_elliptical_symmetry_running_and_gym_rest_quiescence(self) -> None:
        # 1. Fixed rowing stroke rate (~30 SPM = ~1 zero-crossing/s over 30s R21 window -> 30.0 SPM, not 900.0)
        row_v18 = [_v18(50_000 + t, hr=136, dyn=0.16, steps=2, gait=0, gx=0.8, gy=0.1, gz=0.5) for t in range(180)]
        row_r21 = [
            R21SecondSummary(
                unix=50_000 + t,
                accel_rms_g=0.22 if t % 2 == 0 else 0.12,
                gyro_rms_dps=55.0,
            )
            for t in range(180)
        ]
        row_sessions = detect_continuous_workouts(row_v18, row_r21, resting_hr=60.0)
        self.assertEqual(len(row_sessions), 1)
        self.assertEqual(row_sessions[0].sport, SportKind.ROWING)

        # 2. Normal running with high gyro + high steps must not trigger false unknown conflict at low HR lift
        run_low_hr = [
            _v18(51_000 + t, hr=70, dyn=0.32, steps=t * 3, gait=2, gx=0.2, gy=0.9, gz=0.3)
            for t in range(150)
        ]
        run_r21 = [R21SecondSummary(unix=51_000 + t, accel_rms_g=0.32, gyro_rms_dps=95.0) for t in range(150)]
        run_sessions = detect_continuous_workouts(run_low_hr, run_r21, resting_hr=62.0)
        self.assertEqual(len(run_sessions), 1)
        self.assertEqual(run_sessions[0].sport, SportKind.RUNNING)

        # 3. Elliptical with R21 multi-plane gravity oscillation outscores fixed-grip indoor cycling fallback
        ellip_v18 = [
            _v18(
                52_000 + t,
                hr=126,
                dyn=0.14,
                steps=t * 2,
                gait=0,
                gx=0.5 * math.sin(t * 1.4),
                gy=0.5 * math.cos(t * 1.4),
                gz=0.7 + 0.25 * math.sin(t * 1.4),
                spectral_bin=148,
            )
            for t in range(150)
        ]
        ellip_r21 = [R21SecondSummary(unix=52_000 + t, accel_rms_g=0.15, gyro_rms_dps=48.0) for t in range(150)]
        ellip_sessions = detect_continuous_workouts(ellip_v18, ellip_r21, resting_hr=62.0)
        self.assertEqual(len(ellip_sessions), 1)
        self.assertEqual(ellip_sessions[0].sport, SportKind.ELLIPTICAL)

        # 4. Gym post-sets quiescence check preserves rests without overlapping set start boundaries
        set_ax, set_ay, set_az, set_gx, set_gy, set_gz = _synth_gym_wave(14.0, 50.0, 0.4, 0.20, 0.92, 0.20, 0.04, 0.35, 0.10, 8.0)
        rest_quiet = _synth_gym_wave(14.0, 50.0, 0.4, 0.0, 0.0, 1.0, 0.004, 0.004, 0.004, 1.0)
        summary = analyze_gym_session(
            set_ax + rest_quiet[0] + set_ax,
            set_ay + rest_quiet[1] + set_ay,
            set_az + rest_quiet[2] + set_az,
            set_gx + rest_quiet[3] + set_gx,
            set_gy + rest_quiet[4] + set_gy,
            set_gz + rest_quiet[5] + set_gz,
            sample_rate_hz=50.0,
        )
        self.assertEqual(len(summary.sets), 2)
        self.assertEqual(len(summary.rests), 1)
        self.assertAlmostEqual(summary.rests[0].start_unix, summary.sets[0].end_unix, places=2)
        self.assertAlmostEqual(summary.rests[0].end_unix, summary.sets[1].start_unix, places=2)

    def test_v8_unavailable_motion_does_not_become_a_hold_or_embedding(self):
        for ax, ay, az, hz in (
            ([], [], [], 50.0),
            ([0.0] * 12, [0.0] * 11, [1.0] * 12, 50.0),
            ([0.0] * 12, [0.0] * 12, [1.0] * 12, 0.0),
            ([0.0] * 12, [0.0] * 12, [1.0] * 12, float("inf")),
            ([0.0] * 11 + [float("nan")], [0.0] * 12, [1.0] * 12, 50.0),
            ([0.0] * 12, [0.0] * 12, [0.0] * 12, 50.0),
        ):
            with self.subTest(hz=hz, samples=len(ax)):
                f = extract_stationary_hand_features(ax, ay, az, sample_rate_hz=hz,
                                                     hr_bpm=108, resting_hr_bpm=62)
                self.assertEqual(classify_stationary_vs_rest(f).value, "unavailable")
                self.assertEqual(f.as_vector(), [])
                self.assertEqual(embed_biomech_hybrid_79d(ax, ay, az, sample_rate_hz=hz), [])
                self.assertEqual(count_low_amplitude_reps(ax, ay, az, sample_rate_hz=hz), 0)
        rest = _synth_gym_wave(8.0, 50.0, 0.4, 0.0, 0.0, 1.0, 0.002, 0.002, 0.002, 0.5)
        bad_gyro = [float("nan")] * len(rest[0])
        f = extract_stationary_hand_features(*rest[:3], bad_gyro, rest[4], rest[5],
                                             hr_bpm=float("inf"), resting_hr_bpm=62)
        self.assertTrue(f.has_usable_motion)
        self.assertFalse(f.has_gyro)
        self.assertIsNone(f.hr_delta_bpm)
        self.assertEqual(classify_stationary_vs_rest(f), StationaryHandState.STATIONARY_REST)
        self.assertEqual(embed_biomech_hybrid_79d(*rest[:3], bad_gyro, rest[4], rest[5]),
                         embed_biomech_hybrid_79d(*rest[:3]))

    def test_v8_hierarchy_abstains_on_incomplete_model_and_cross_family_tie(self):
        def score(centroids, families, **kw):
            return score_biomech_hierarchical([1.0], [0.0], [1.0], [1.0], [0.0], centroids, families, **kw)
        for centroids, families in (
            ({"triband": [[1.0]]}, {}),
            ({"row": []}, {"row": "horizontal_pull"}),
            ({"row": [[1.0, 0.0]]}, {"row": "horizontal_pull"}),
            ({"row": [[float("nan")]]}, {"row": "horizontal_pull"}),
            ({"row": [[1.0]]}, {"row": "unknown"}),
        ):
            with self.subTest(centroids=centroids, families=families):
                self.assertEqual(score(centroids, families)[:2], (None, None))
        self.assertEqual(score_biomech_hierarchical([1.0], [0.0], [], [1.0], [0.0],
                                                  {"row": [[1.0]]}, {"row": "horizontal_pull"})[:2], (None, None))
        for labels in (("row", "press"), ("press", "row")):
            self.assertEqual(score({label: [[1.0]] for label in labels},
                                   {"row": "horizontal_pull", "press": "horizontal_push"})[:2], (None, None))
        self.assertEqual(score({"row": [[1.0]], "press": [[0.5]]},
                               {"row": "horizontal_pull", "press": "horizontal_push"})[:2],
                         ("horizontal_pull", "row"))

    def test_v8_stationary_hand_low_amp_reps_and_biomech_hierarchy(self):
        # 1. Stationary dead-still rest must NOT trigger isometric hold without HR elevation
        rest = _synth_gym_wave(8.0, 50.0, 0.4, 0.0, 0.0, 1.0, 0.002, 0.002, 0.002, 0.5)
        f_rest = extract_stationary_hand_features(*rest, sample_rate_hz=50.0)
        self.assertEqual(classify_stationary_vs_rest(f_rest), StationaryHandState.STATIONARY_REST)
        self.assertEqual(count_low_amplitude_reps(*rest, sample_rate_hz=50.0), 0)

        # 2. Same still posture WITH elevated HR delta (>=25 bpm) classifies as isometric static hold with 0 invented reps
        f_iso = extract_stationary_hand_features(*rest, sample_rate_hz=50.0, hr_bpm=108.0, resting_hr_bpm=62.0)
        self.assertEqual(classify_stationary_vs_rest(f_iso), StationaryHandState.ISOMETRIC_STATIC_HOLD)
        self.assertEqual(count_low_amplitude_reps(*rest, sample_rate_hz=50.0), 0)

        # 3. Periodic low-amplitude wave (~0.04 g RMS) yields low_amp_periodic and positive rep count
        low = _synth_gym_wave(12.0, 50.0, 0.5, 0.0, 0.98, 0.10, 0.0, 0.056, 0.0, 6.0)
        f_low = extract_stationary_hand_features(*low, sample_rate_hz=50.0)
        self.assertGreaterEqual(f_low.dyn_rms_g, 0.025)
        self.assertLess(f_low.dyn_rms_g, 0.06)
        self.assertEqual(classify_stationary_vs_rest(f_low), StationaryHandState.LOW_AMP_PERIODIC)
        low_reps = count_low_amplitude_reps(*low, sample_rate_hz=50.0)
        self.assertGreaterEqual(low_reps, 4)
        self.assertLessEqual(low_reps, 7)

        # 4. High-amplitude dynamic cardio (>0.06 g) must return 0 from low-amplitude rep counter
        dyn = _synth_gym_wave(10.0, 50.0, 1.0, 0.0, 0.9, 0.2, 0.3, 0.5, 0.3, 90.0)
        self.assertEqual(classify_stationary_vs_rest(extract_stationary_hand_features(*dyn, sample_rate_hz=50.0)), StationaryHandState.DYNAMIC_EXERCISE)
        self.assertEqual(count_low_amplitude_reps(*dyn, sample_rate_hz=50.0), 0)

        # 5. Biomechanical family taxonomy separates chest vs shoulder press and curl vs row
        self.assertEqual(biomechanical_family(ExerciseKind.BENCH_PRESS), BiomechanicalFamily.HORIZONTAL_PUSH)
        self.assertEqual(biomechanical_family(ExerciseKind.CHEST_PRESS), BiomechanicalFamily.HORIZONTAL_PUSH)
        self.assertEqual(biomechanical_family(ExerciseKind.SHOULDER_PRESS), BiomechanicalFamily.VERTICAL_PUSH)
        self.assertEqual(biomechanical_family(ExerciseKind.BICEP_CURL), BiomechanicalFamily.ELBOW_FLEXION_EXTENSION)
        self.assertEqual(biomechanical_family(ExerciseKind.DUMBBELL_ROW), BiomechanicalFamily.HORIZONTAL_PULL)
        self.assertEqual(biomechanical_family(ExerciseKind.PULL_UP), BiomechanicalFamily.VERTICAL_PULL)

        # 6. 79-D embedding dimension and hierarchical family fallback when exact margin is tied
        e79 = embed_biomech_hybrid_79d(*low, sample_rate_hz=50.0)
        self.assertEqual(len(e79), 79)
        fam_map = {"bench_press": "horizontal_push", "chest_press": "horizontal_push"}
        mu = [0.0] * 4
        sd = [1.0] * 4
        fw = [1.0] * 4
        wg = [0.0] * 4
        centroids = {"bench_press": [[1.0, 0.0, 0.0, 0.0]], "chest_press": [[1.0, 0.0, 0.0, 0.0]]}
        fam, exact, fam_sim, _ = score_biomech_hierarchical(
            [1.0, 0.0, 0.0, 0.0], mu, sd, fw, wg, centroids, fam_map, fam_min_sim=0.5, exact_min_margin=0.05
        )
        self.assertEqual(fam, "horizontal_push")
        self.assertIsNone(exact)
        self.assertAlmostEqual(fam_sim, 1.0, places=6)

    def test_v9_invalid_model_rejects_without_scoring_or_labels(self):
        m = load_default_v9_subspace_ood_model()
        wave = _synth_gym_wave(4.0, 25, 0.45, 0.15, 0.90, 0.25, 0.05, 0.55, 0.05, 22)
        for changes in (
            {"family_by_label": {}},
            {"fisher_sd": ()},
            {"pca_proj": ((),)},
            {"diag_cls_stats": {}},
            {"gate_weights": ()},
            {"fisher_centroids": {"bad": ()}},
            {"gate_threshold": float("nan")},
        ):
            with self.subTest(changes=list(changes)):
                dec = score_subspace_ood_gate(*wave, model=replace(m, **changes), sample_rate_hz=25)
                self.assertFalse(dec.accepted)
                self.assertEqual(dec.rejected_reason, "invalid_model")
                self.assertIsNone(dec.top_exercise)
                self.assertIsNone(dec.top_family)
                self.assertIsNone(dec.hierarchical_exercise)
        # A valid bundle and valid movement must retain the original result.
        valid = score_subspace_ood_gate(*wave, model=m, sample_rate_hz=25)
        self.assertEqual(valid.rejected_reason, "subspace_ood")
        self.assertAlmostEqual(valid.ood_prob, 0.22358764354387986, places=6)
        self.assertAlmostEqual(valid.dffs, 1.2334263555039622, places=6)
        zero = [0.0] * 100
        missing = score_subspace_ood_gate(zero, zero, zero, model=m, sample_rate_hz=25)
        self.assertFalse(missing.accepted)
        self.assertEqual(missing.rejected_reason, "unavailable_motion")
        tie = replace(m, fisher_centroids={label: (m.fisher_centroids["pushups"][0],)
                                           for label in ("pushups", "dumbbell_rows")},
                      gate_weights=(0.0,) * 11, gate_bias=30.0)
        tied = score_subspace_ood_gate(*wave, model=tie, sample_rate_hz=25)
        self.assertTrue(tied.accepted)  # OOD acceptance is distinct from exercise identity.
        self.assertIsNone(tied.top_exercise)
        self.assertIsNone(tied.top_family)
        self.assertIsNone(tied.hierarchical_exercise)

    def test_v9_shadow_discards_malformed_accel_records(self):
        raw_imu = {}
        samples = [_v18(1000 + i) for i in range(4)]
        for i in range(4):
            raw_imu[1000 + i] = IMUBuffer(
                header=RecordHeader(version=21, flags=0x80, record_index=i, unix=1000 + i, subsec_q15=0),
                accel_g=[(0.0, 1.0, 0.0)] * 24 + [(0.0, 1.0)] if i == 1 else [(0.0, 1.0, 0.0)] * 25,
                gyro_dps=[],
            )
        self.assertEqual(evaluate_shadow_gym_ood(samples, raw_imu), (0, 0, 0, 0))

    def test_v9_subspace_ood_gate_and_continuous_shadow_integration(self):
        model = load_default_v9_subspace_ood_model()
        self.assertEqual(len(model.pca_proj), 20)
        self.assertEqual(len(model.fisher_mu), 79)

        # 1. Stationary rest & chaotic OOD bursts must reject with no false reps
        rest = _synth_gym_wave(4.0, 25.0, 0.4, 0.0, 0.0, 1.0, 0.002, 0.002, 0.002, 0.5)
        dec_rest = score_subspace_ood_gate(*rest, model=model, sample_rate_hz=25.0)
        self.assertFalse(dec_rest.accepted)
        self.assertEqual(dec_rest.rejected_reason, "low_motion")

        # High-frequency asymmetric gait/jumping-like burst far from 79-D gym manifold
        ood_n = 100
        ood_ax = [0.45 * math.sin(2.0 * math.pi * 2.4 * (i / 25.0)) + 0.35 * ((-1) ** (i % 3)) for i in range(ood_n)]
        ood_ay = [-0.2 + 0.55 * math.cos(2.0 * math.pi * 2.2 * (i / 25.0)) for i in range(ood_n)]
        ood_az = [0.8 + 0.40 * math.sin(2.0 * math.pi * 2.7 * (i / 25.0)) for i in range(ood_n)]
        ood_gx = [140.0 * math.sin(2.0 * math.pi * 2.6 * (i / 25.0)) for i in range(ood_n)]
        ood_gy = [110.0 * math.cos(2.0 * math.pi * 2.4 * (i / 25.0)) for i in range(ood_n)]
        ood_gz = [95.0 * math.sin(2.0 * math.pi * 2.9 * (i / 25.0)) for i in range(ood_n)]
        dec_ood = score_subspace_ood_gate(ood_ax, ood_ay, ood_az, ood_gx, ood_gy, ood_gz, model=model, sample_rate_hz=25.0)
        self.assertFalse(dec_ood.accepted)
        self.assertEqual(dec_ood.rejected_reason, "subspace_ood")
        self.assertGreater(dec_ood.dffs, 0.0)

        # 2. Continuous strength workout with between-set rest & walking transition:
        #    evaluate_shadow_gym_ood rejects rest & chaotic/walking windows without changing primary sport
        t0 = 20_000
        samples = []
        r21_sums = []
        raw_imu = {}
        for u in range(300):
            ux = t0 + u
            # 0..119s: strength set 1; 120..159s: stationary rest; 160..199s: walking between machines; 200..299s: strength set 2
            in_rest = 120 <= u < 160
            in_walk = 160 <= u < 200
            dyn = 0.005 if in_rest else (0.14 if in_walk else (0.22 if (u % 4 != 0) else 0.04))
            hr = 98 if in_rest else (112 if in_walk else 128)
            steps = (u - 160) * 2 if in_walk else 0
            gait = 1 if in_walk else 0
            samples.append(
                _v18(
                    ux,
                    hr=hr,
                    dyn=dyn,
                    gx=(0.8 if (not in_rest and (u // 6) % 2 == 1) else 0.0),
                    gz=(0.2 if (not in_rest and (u // 6) % 2 == 1) else 1.0),
                    steps=steps,
                    gait=gait,
                    spectral_bin=45,
                )
            )
            r21_sums.append(R21SecondSummary(unix=ux, accel_rms_g=dyn, gyro_rms_dps=(4.0 if in_rest else 42.0)))
            acc_25 = []
            gyr_25 = []
            for j in range(25):
                t = u + j / 25.0
                if in_rest:
                    acc_25.append((0.0, 0.0, 1.0))
                    gyr_25.append((0.5, 0.5, 0.5))
                elif in_walk:
                    acc_25.append((0.45 * math.sin(2.0 * math.pi * 2.4 * t), 0.50 * math.cos(2.0 * math.pi * 2.2 * t), 0.85 + 0.35 * math.sin(2.0 * math.pi * 2.6 * t)))
                    gyr_25.append((130.0 * math.sin(2.0 * math.pi * 2.5 * t), 95.0 * math.cos(2.0 * math.pi * 2.3 * t), 85.0 * math.sin(2.0 * math.pi * 2.8 * t)))
                else:
                    acc_25.append((0.15 + 0.05 * math.sin(2.0 * math.pi * 0.45 * t), 0.90 + 0.55 * math.sin(2.0 * math.pi * 0.45 * t), 0.25 + 0.05 * math.sin(2.0 * math.pi * 0.45 * t)))
                    gyr_25.append((22.0 * math.cos(2.0 * math.pi * 0.45 * t), 6.0 * math.sin(2.0 * math.pi * 0.45 * t), 4.0 * math.cos(2.0 * math.pi * 0.45 * t)))
            raw_imu[ux] = IMUBuffer(
                header=RecordHeader(version=21, flags=0x80, record_index=ux, unix=ux, subsec_q15=0),
                accel_g=acc_25,
                gyro_dps=gyr_25,
            )
        sg_acc, sg_rej, _, _ = evaluate_shadow_gym_ood(samples, raw_imu, ood_model=model)
        self.assertGreaterEqual(sg_rej, 20)  # both 40s rest (10w) + 40s OOD gait/bursts (10w) rejected
        self.assertGreaterEqual(sg_acc + sg_rej, 70)

        sessions = detect_continuous_workouts(
            samples, r21_sums, resting_hr=62.0, r21_raw_by_unix=raw_imu, enable_titan_v2=False, shadow_gym_ood_model=model
        )
        self.assertEqual(len(sessions), 1)
        self.assertEqual(sessions[0].sport, SportKind.STRENGTH_TRAINING)
        self.assertGreaterEqual(sessions[0].shadow_gym_ood_rejected_windows, 15)

    def test_gym_set_identity_relabel_stale_conflicting_interrupted_and_migration(self) -> None:
        import math
        import os
        import sqlite3
        import tempfile
        from dataclasses import replace
        from whoop.gym_exercise_intelligence import (
            ExerciseSetSegment,
            RepEvent,
            analyze_gym_session,
            ensure_shadow_gym_set_table,
            merge_shadow_gym_sets,
            persist_shadow_gym_sets,
            query_shadow_gym_sets,
        )

        base_t = 1798100000.0
        reps_6 = tuple(
            RepEvent(base_t + i * 2.0, base_t + i * 2.0 + 0.5, base_t + i * 2.0 + 1.0, base_t + i * 2.0 + 1.5, 0.3)
            for i in range(6)
        )
        orig = ExerciseSetSegment(
            base_t,
            base_t + 12.0,
            ExerciseKind.BENCH_PRESS,
            6,
            0.65,
            "r21_primary_100hz",
            observed_single_wrist_reps=6,
            rep_events=reps_6,
            set_id="set-01",
            session_id="sess-01",
            revision=1,
            provenance="r21_primary_100hz",
        )
        relabeled = replace(
            orig,
            exercise=ExerciseKind.SHOULDER_PRESS,
            rep_count=5,
            confidence=0.93,
            observed_single_wrist_reps=5,
            rep_events=reps_6[:-1],
            revision=2,
        )

        # 1. Known-to-known relabel replaces rather than duplicating (5 reps, not 6+5=11) + idempotent replay
        for auth in (False, True):
            conn = sqlite3.connect(":memory:")
            try:
                persist_shadow_gym_sets(conn, "synthetic_device_A", [orig])
                persist_shadow_gym_sets(conn, "synthetic_device_A", [relabeled], authoritative=auth)
                persist_shadow_gym_sets(conn, "synthetic_device_A", [relabeled], authoritative=auth)
                rows = query_shadow_gym_sets(conn, "synthetic_device_A")
                self.assertEqual(len(rows), 1)
                self.assertEqual(rows[0].exercise, ExerciseKind.SHOULDER_PRESS)
                self.assertEqual(rows[0].rep_count, 5)
                self.assertEqual(len(rows[0].rep_events), 5)
                self.assertEqual(rows[0].revision, 2)
                self.assertEqual(rows[0].set_id, "set-01")
                self.assertEqual(rows[0].session_id, "sess-01")

                # 2. Stale revision (rev=1) and conflicting same-revision (rev=2, squat) rejected even if authoritative=True
                stale = replace(orig, revision=1)
                conflicting = replace(relabeled, exercise=ExerciseKind.SQUAT, rep_count=4, rep_events=reps_6[:4], revision=2)
                persist_shadow_gym_sets(conn, "synthetic_device_A", [stale, conflicting], authoritative=True)
                after_reject = query_shadow_gym_sets(conn, "synthetic_device_A")
                self.assertEqual(len(after_reject), 1)
                self.assertEqual(after_reject[0].exercise, ExerciseKind.SHOULDER_PRESS)
                self.assertEqual(after_reject[0].rep_count, 5)

                # 3. Low-provenance r22 cannot clobber r21 even with higher revision when authoritative=False
                low_prov = replace(relabeled, exercise=ExerciseKind.SQUAT, rep_count=7, source="r22_tag6_fallback", provenance="r22_tag6_fallback", revision=3)
                persist_shadow_gym_sets(conn, "synthetic_device_A", [low_prov], authoritative=False)
                self.assertEqual(query_shadow_gym_sets(conn, "synthetic_device_A")[0].exercise, ExerciseKind.SHOULDER_PRESS)

                # 4. Higher-provenance user_correction upgrades rev=2, blocks subsequent r21 rev=3, and allows rev=3 user relabel
                user_v2 = replace(relabeled, exercise=ExerciseKind.CHEST_PRESS, rep_count=5, provenance="user_correction", revision=2)
                persist_shadow_gym_sets(conn, "synthetic_device_A", [user_v2])
                r21_v3 = replace(relabeled, exercise=ExerciseKind.BENCH_PRESS, rep_count=6, provenance="r21_primary_100hz", revision=3)
                persist_shadow_gym_sets(conn, "synthetic_device_A", [r21_v3], authoritative=False)
                cur_row = query_shadow_gym_sets(conn, "synthetic_device_A")[0]
                self.assertEqual(cur_row.exercise, ExerciseKind.CHEST_PRESS)
                self.assertEqual(cur_row.provenance, "user_correction")

                user_v3_shifted = replace(
                    user_v2,
                    start_unix=base_t + 120.0,
                    end_unix=base_t + 130.0,
                    exercise=ExerciseKind.BENCH_PRESS,
                    rep_count=4,
                    rep_events=reps_6[:4],
                    revision=3,
                )
                persist_shadow_gym_sets(conn, "synthetic_device_A", [user_v3_shifted], authoritative=True)
                shifted_rows = query_shadow_gym_sets(conn, "synthetic_device_A")
                self.assertEqual(len(shifted_rows), 1)
                self.assertEqual(shifted_rows[0].exercise, ExerciseKind.BENCH_PRESS)
                self.assertEqual(shifted_rows[0].rep_count, 4)
                self.assertEqual(shifted_rows[0].start_unix, base_t + 120.0)
            finally:
                conn.close()

        # 5. Adjacent sets, distinct sessions (never dedup by overlap alone), and device isolation
        adj_a = orig
        adj_b = replace(
            orig,
            start_unix=base_t + 12.0,
            end_unix=base_t + 24.0,
            exercise=ExerciseKind.BENCH_PRESS,
            set_id="set-02",
        )
        overlap_distinct_id = replace(orig, set_id="set-03", start_unix=base_t + 1.0, end_unix=base_t + 11.0)
        distinct_sess = replace(orig, session_id="sess-02", start_unix=base_t + 50.0, end_unix=base_t + 62.0)
        merged_adj = merge_shadow_gym_sets([adj_a], [adj_b, overlap_distinct_id, distinct_sess])
        self.assertEqual(len(merged_adj), 4)

        conn_iso = sqlite3.connect(":memory:")
        try:
            persist_shadow_gym_sets(conn_iso, "synthetic_device_A", [adj_a, adj_b])
            persist_shadow_gym_sets(conn_iso, "synthetic_device_B", [relabeled])
            self.assertEqual(len(query_shadow_gym_sets(conn_iso, "synthetic_device_A")), 2)
            dev_b = query_shadow_gym_sets(conn_iso, "synthetic_device_B")
            self.assertEqual(len(dev_b), 1)
            self.assertEqual(dev_b[0].exercise, ExerciseKind.SHOULDER_PRESS)
        finally:
            conn_iso.close()

        # 6. Interrupted persistence rolls back atomically leaving prior committed sets intact
        with tempfile.TemporaryDirectory() as tmpdir:
            db_path = os.path.join(tmpdir, "interrupted.sqlite")
            conn = sqlite3.connect(db_path)
            try:
                persist_shadow_gym_sets(conn, "dev_int", [orig])
                conn.execute(
                    "CREATE TEMP TRIGGER abort_relabel_write BEFORE INSERT ON shadow_gym_set "
                    "WHEN NEW.exercise = 'shoulder_press' "
                    "BEGIN SELECT RAISE(ABORT, 'simulated interrupt'); END;"
                )
                with self.assertRaises(sqlite3.DatabaseError):
                    persist_shadow_gym_sets(conn, "dev_int", [relabeled], authoritative=True)
                conn.execute("DROP TRIGGER temp.abort_relabel_write")
                preserved = query_shadow_gym_sets(conn, "dev_int")
                self.assertEqual(len(preserved), 1)
                self.assertEqual(preserved[0].exercise, ExerciseKind.BENCH_PRESS)
                self.assertEqual(preserved[0].rep_count, 6)
            finally:
                conn.close()

            # 7. Backward-compatible migration from 4-column v2 schema with legacy ambiguous & identified payloads
            v2_path = os.path.join(tmpdir, "legacy_v2.sqlite")
            raw = sqlite3.connect(v2_path)
            try:
                raw.execute(
                    "CREATE TABLE shadow_gym_set ("
                    "source TEXT NOT NULL, start_unix INTEGER NOT NULL, exercise TEXT NOT NULL, payload BLOB NOT NULL, "
                    "PRIMARY KEY(source, start_unix, exercise)) WITHOUT ROWID"
                )
                raw.execute(
                    "INSERT INTO shadow_gym_set (source, start_unix, exercise, payload) VALUES (?, ?, ?, ?)",
                    ("mig-dev", 1000, "bench_press", b'{"startUnix":1000,"endUnix":1015,"exercise":"bench_press","repCount":6,"confidence":0.91,"source":"r21_primary_100hz"}'),
                )
                raw.execute(
                    "INSERT INTO shadow_gym_set (source, start_unix, exercise, payload) VALUES (?, ?, ?, ?)",
                    ("mig-dev", 1000, "squat", b'{"startUnix":1000,"endUnix":1015,"exercise":"squat","repCount":5,"confidence":0.89,"source":"r21_primary_100hz"}'),
                )
                raw.execute(
                    "INSERT INTO shadow_gym_set (source, start_unix, exercise, payload) VALUES (?, ?, ?, ?)",
                    ("mig-dev", 2000, "bench_press", b'{"startUnix":2000,"endUnix":2012,"exercise":"bench_press","repCount":6,"confidence":0.70,"source":"r21_primary_100hz","setID":"set-2000","sessionID":"sess-mig","revision":1,"provenance":"r21_primary_100hz"}'),
                )
                raw.commit()
            finally:
                raw.close()

            reopened = sqlite3.connect(v2_path)
            try:
                ensure_shadow_gym_set_table(reopened)
                ensure_shadow_gym_set_table(reopened)
                loaded = query_shadow_gym_sets(reopened, "mig-dev")
                self.assertEqual(len(loaded), 3)
                mig_relabel = ExerciseSetSegment(
                    2000.0, 2012.0, ExerciseKind.SHOULDER_PRESS, 5, 0.94, "r21_primary_100hz",
                    set_id="set-2000", session_id="sess-mig", revision=2, provenance="r21_primary_100hz",
                )
                persist_shadow_gym_sets(reopened, "mig-dev", [mig_relabel], authoritative=True)
                after_mig = query_shadow_gym_sets(reopened, "mig-dev")
                self.assertEqual(len(after_mig), 3)
                self.assertEqual([(r.start_unix, r.exercise, r.rep_count) for r in after_mig], [
                    (1000.0, ExerciseKind.BENCH_PRESS, 6),
                    (1000.0, ExerciseKind.SQUAT, 5),
                    (2000.0, ExerciseKind.SHOULDER_PRESS, 5),
                ])
            finally:
                reopened.close()

            # 7b. Distinct set identities sharing the exact same legacy SQLite key (source, start_unix, exercise)
            # must all survive without clobbering, support 4-tuple cursor pagination, late-arriving boundary changes,
            # stale boundary rejection, and atomic overflow rollback.
            shared_path = os.path.join(tmpdir, "shared_legacy_key.sqlite")
            conn_shared = sqlite3.connect(shared_path)
            try:
                shared_a = ExerciseSetSegment(
                    1000.1, 1012.0, ExerciseKind.BENCH_PRESS, 6, 0.90, "r21_primary_100hz",
                    set_id="set-shared-a", session_id="sess-01", revision=1, provenance="r21_primary_100hz",
                )
                shared_b = ExerciseSetSegment(
                    1000.4, 1014.0, ExerciseKind.BENCH_PRESS, 5, 0.91, "r21_primary_100hz",
                    set_id="set-shared-b", session_id="sess-01", revision=1, provenance="r21_primary_100hz",
                )
                shared_other_sess = ExerciseSetSegment(
                    1000.0, 1011.0, ExerciseKind.BENCH_PRESS, 7, 0.92, "r21_primary_100hz",
                    set_id="set-shared-a", session_id="sess-02", revision=1, provenance="r21_primary_100hz",
                )
                persist_shadow_gym_sets(conn_shared, "dev-shared", [shared_a, shared_b])
                persist_shadow_gym_sets(conn_shared, "dev-shared", [shared_other_sess])
                loaded_shared = query_shadow_gym_sets(conn_shared, "dev-shared")
                self.assertEqual(len(loaded_shared), 3)
                self.assertEqual(
                    {(r.session_id, r.set_id, r.rep_count) for r in loaded_shared},
                    {("sess-01", "set-shared-a", 6), ("sess-01", "set-shared-b", 5), ("sess-02", "set-shared-a", 7)},
                )

                # 4-tuple keyset pagination across shared legacy key returns every item with limit=1
                paged_ids: list[tuple[str | None, str | None]] = []
                cu: int | None = None
                cex: ExerciseKind | None = None
                csess: str | None = None
                csid: str | None = None
                while True:
                    pg = query_shadow_gym_sets(
                        conn_shared, "dev-shared", limit=1,
                        before_start_unix=cu, before_exercise=cex,
                        before_session_id=csess, before_set_id=csid,
                    )
                    if not pg:
                        break
                    paged_ids.append((pg[0].session_id, pg[0].set_id))
                    cu = int(round(pg[0].start_unix))
                    cex = pg[0].exercise
                    csess = pg[0].session_id
                    csid = pg[0].set_id
                self.assertEqual(
                    paged_ids,
                    [("sess-02", "set-shared-a"), ("sess-01", "set-shared-b"), ("sess-01", "set-shared-a")],
                )

                # Late-arriving boundary change + relabel moves shared_a to 1120s (outside 60s window) without dropping shared_b
                moved_a = replace(
                    shared_a, start_unix=1120.0, end_unix=1130.0,
                    exercise=ExerciseKind.SHOULDER_PRESS, rep_count=4, revision=2,
                )
                persist_shadow_gym_sets(conn_shared, "dev-shared", [moved_a], authoritative=True)
                # Stale rev=1 at old boundary 1000.1 must be rejected and must not resurrect or overwrite rev=2
                persist_shadow_gym_sets(conn_shared, "dev-shared", [shared_a], authoritative=True)
                after_move = query_shadow_gym_sets(conn_shared, "dev-shared")
                self.assertEqual(
                    {(r.session_id, r.set_id, r.exercise, r.start_unix, r.rep_count, r.revision) for r in after_move},
                    {
                        ("sess-01", "set-shared-b", ExerciseKind.BENCH_PRESS, 1000.4, 5, 1),
                        ("sess-02", "set-shared-a", ExerciseKind.BENCH_PRESS, 1000.0, 7, 1),
                        ("sess-01", "set-shared-a", ExerciseKind.SHOULDER_PRESS, 1120.0, 4, 2),
                    },
                )

                # Rollback on overflow write failure preserves all prior rows atomically
                conn_shared.execute(
                    "CREATE TEMP TRIGGER abort_overflow BEFORE INSERT ON shadow_gym_set_overflow "
                    "BEGIN SELECT RAISE(ABORT, 'simulated overflow interrupt'); END;"
                )
                shared_c = replace(shared_b, set_id="set-shared-c", rep_count=8)
                with self.assertRaises(sqlite3.DatabaseError):
                    persist_shadow_gym_sets(conn_shared, "dev-shared", [shared_c])
                conn_shared.execute("DROP TRIGGER temp.abort_overflow")
                self.assertEqual(len(query_shadow_gym_sets(conn_shared, "dev-shared")), 3)
            finally:
                conn_shared.close()

        # 8. Identical-input Python/Swift parity waveform emits deterministic set_id, session_id, revision, provenance
        n = int(6 * 1.5 * 100)
        wave = [0.5 * math.sin(2.0 * math.pi * i / (1.5 * 100.0)) for i in range(n)]
        ax = wave + [0.0] * 1100 + wave
        ay = [0.0] * len(ax)
        az = [1.0] * len(ax)
        parity_report = analyze_gym_session(ax, ay, az, sample_rate_hz=100.0, start_unix=base_t, strict_periodic_gate=True)
        self.assertEqual(
            [(s.set_id, s.session_id, s.revision, s.provenance, s.exercise, s.rep_count, len(s.rep_events)) for s in parity_report.sets],
            [
                ("set-1798100001440-1798100008430", "gym-1798100000000", 1, "r21_primary_100hz", ExerciseKind.DUMBBELL_ROW, 5, 5),
                ("set-1798100019890-1798100028430", "gym-1798100000000", 1, "r21_primary_100hz", ExerciseKind.DUMBBELL_ROW, 6, 6),
            ],
        )
        self.assertEqual(parity_report.total_reps, 11)
        self.assertEqual(len(parity_report.rests), 1)

    def test_gym_rejected_candidate_does_not_mutate_previous_set_ownership(self) -> None:
        from contextlib import ExitStack
        from unittest.mock import patch
        import whoop.gym_exercise_intelligence as gei
        from whoop.gym_exercise_intelligence import RepEvent

        b, sp = ExerciseKind.BENCH_PRESS, ExerciseKind.SHOULDER_PRESS
        seed = [1, 2, 3, 12, 13, 14, 15, 16, 17]
        labels = [(b, 0.9)] * 3 + [(sp, 0.9)] * 3 + [(b, 0.9), (b, 0.9), (sp, 0.9)]
        cc_global = [[0.3, 1.1, 1.9, 2.7, 3.5], [11.0, 12.0, 13.2, 14.4], [14.6, 16.0, 17.0]]
        origins = [0.0, 9.5, 12.5]

        def make_cc(times: list[float], base: float):
            rel = [t - base for t in times]
            return rel, 0, [RepEvent(max(0.0, t - 0.5), max(0.0, t - 0.2), t, t + 0.1, 0.3) for t in rel]

        good = (5, {"is_periodic_set": True, "acf": 0.8, "ibi_cv": 0.05, "dyn_rms": 0.2, "ang_rom_deg": 30.0})
        bad = (0, {"is_periodic_set": False, "acf": 0.1, "ibi_cv": 1.0, "dyn_rms": 0.01, "ang_rom_deg": 0.0})

        def run_case(reject_index: int | None):
            gate = [good] * 6
            if reject_index is not None:
                gate[2 * reject_index + 1] = bad
            with ExitStack() as stack:
                specs = {
                    "_count_reps_detailed": {"return_value": (seed, 0)},
                    "classify_exercise_window": {"side_effect": labels},
                    "classify_shadow_70d": {"return_value": (b, 0.9)},
                    "classify_canonical_shadow_56d": {"return_value": (b, 0.9)},
                    "classify_hierarchical_shadow_65d": {"return_value": (ExerciseFamily.PRESS, b, 0.9)},
                    "assess_r21_window_quality_v2": {"return_value": (True, None, None)},
                    "count_reps_physics_v2": {"side_effect": gate},
                    "load_default_titan_v2_bundle": {"return_value": None},
                    "_detect_rep_events_internal": {"side_effect": [make_cc(x, y) for x, y in zip(cc_global, origins)]},
                }
                mocks = {k: stack.enter_context(patch.object(gei, k, **v)) for k, v in specs.items()}
                summary = gei.analyze_gym_session([0.0] * 2200, [0.0] * 2200, [1.0] * 2200, sample_rate_hz=100, strict_periodic_gate=True)
                self.assertEqual(mocks["count_reps_physics_v2"].call_count, 6)
                return [
                    (s.start_unix, s.end_unix, s.exercise, s.rep_count, len(s.rep_events), [e.return_s for e in s.rep_events])
                    for s in summary.sets
                ]

        self.assertEqual(
            run_case(None),
            [
                (0.0, 3.0, b, 5, 5, [0.3, 1.1, 1.9, 2.7, 3.5]),
                (11.0, 14.0, b, 3, 3, [11.0, 12.0, 13.2]),
                (14.0, 17.0, sp, 3, 3, [14.6, 16.0, 17.0]),
            ],
        )
        self.assertEqual(
            run_case(0),
            [
                (11.0, 14.0, b, 3, 3, [11.0, 12.0, 13.2]),
                (14.0, 17.0, sp, 3, 3, [14.6, 16.0, 17.0]),
            ],
        )
        self.assertEqual(
            run_case(1),
            [
                (0.0, 3.0, b, 5, 5, [0.3, 1.1, 1.9, 2.7, 3.5]),
                (14.0, 17.0, sp, 3, 3, [14.6, 16.0, 17.0]),
            ],
        )
        self.assertEqual(
            run_case(2),
            [
                (0.0, 3.0, b, 5, 5, [0.3, 1.1, 1.9, 2.7, 3.5]),
                (11.0, 14.0, b, 4, 4, [11.0, 12.0, 13.2, 14.4]),
            ],
        )


if __name__ == "__main__":
    unittest.main()
