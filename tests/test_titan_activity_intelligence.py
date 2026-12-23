"""Regression and Python/Swift parity tests for STRAP TITAN Activity Intelligence."""

import math
import unittest

from whoop.titan_activity_intelligence import (
    EXPORT_ACTIVITY_TAXONOMY,
    LifecycleState,
    OrientationMode,
    SPORT_TO_FAMILY,
    TitanActivityFamily,
    TitanCausalHMMFilter,
    TitanFeatureVector,
    TitanPrototype,
    TitanPrototypeBundle,
    TitanPersonalizationOverlay,
    TitanSportSublabel,
    TitanMultisportStateMachine,
    TitanUnknownDiscoveryTracker,
    assess_r21_window_quality_v2,
    calibrate_titan_classifier,
    count_reps_physics_v2,
    extract_titan_cardio_features,
    extract_titan_cardio_features_v2,
    extract_titan_gym_features,
    extract_titan_gym_features_v2,
    fit_titan_classifier,
    load_default_titan_v2_bundle,
    score_titan_classifier,
    score_titan_forest_v2,
)
from whoop.continuous_activity_intelligence import R21SecondSummary, SportKind, _extract_window_raw_imu, detect_continuous_workouts
from whoop.gym_exercise_intelligence import analyze_gym_session
from whoop.records import IMUBuffer, RecordHeader, V18Sample


def _synth_imu(
    *,
    gx_mean: float,
    gy_mean: float,
    gz_mean: float,
    amp_x: float,
    amp_y: float,
    amp_z: float,
    gyro_amp: float,
    freq_hz: float = 0.45,
    hz: float = 50.0,
    n: int = 200,
    phase: float = 0.0,
):
    ax, ay, az, gx, gy, gz = [], [], [], [], [], []
    for i in range(n):
        t = i / hz
        s = math.sin(2.0 * math.pi * freq_hz * t + phase)
        c = math.cos(2.0 * math.pi * freq_hz * t + phase)
        ax.append(gx_mean + amp_x * s)
        ay.append(gy_mean + amp_y * s)
        az.append(gz_mean + amp_z * s)
        gx.append(gyro_amp * c)
        gy.append(0.35 * gyro_amp * s)
        gz.append(0.20 * gyro_amp * c)
    return ax, ay, az, gx, gy, gz


# Complete golden feature vectors shared verbatim with Swift XCTest
# TitanActivityIntelligenceTests (expectedGym37 / expectedCardio43). Pinning every
# dimension - not just head/tail - catches Python/Swift parity drift in any feature.
GOLDEN_GYM_37 = [
    0.9515860434, -0.9432469746, 0.3131126491, 0.1106599016, 0.9755372174,
    0.1829132283, 0.1219421522, 0.8494059769, 0.5277399800, 1.0000000000,
    0.8494059769, 0.2042527470, 0.1760371051, 0.1994920783, 0.0578965032,
    0.1272248741, -1.3980656222, 0.1062500000, 0.1978416064, 0.3725785980,
    0.7284997276, 0.4283300969, 0.5484000673, 0.0181596420, 0.0051101938,
    0.3469396009, -0.4954080304, -0.3719994706, 0.2551318183, 1.0953837043,
    0.8783135073, 0.8650757649, 0.9078556503, 0.9776319653, 0.9284826489,
    0.3216158726, 0.1856965298,
]
GOLDEN_CARDIO_43 = [
    0.9282791216, 0.3094263739, 0.2062842493, 0.6777979675, 0.6782510930,
    0.2043404200, 0.2014486594, 0.0391439150, 0.9843758316, 0.1424321019,
    1.2913279183, 3.5641064244, 2.6675696637, 0.3907240637, 2.8400007422,
    1.3376274937, 0.4809550695, 0.4932044112, 0.0000000000, 0.0258405193,
    0.1083577159, 0.1064676428, 0.4768233438, 0.3083512975, 0.0618351265,
    0.0498437817, 0.0740130941, 0.8143079977, -0.8460320666, -0.3014339684,
    0.6763142034, -0.3821711569, 0.2393457718, 0.4630509094, -0.7140016954,
    0.0267104653, -0.5310495732, -0.6048045621, 0.5083953745, -0.7532246809,
    0.0428520372, -0.5546147889, -0.6339950374,
]


class TestTitanActivityIntelligence(unittest.TestCase):
    @staticmethod
    def _schema_fixture(x, size=1):
        return TitanFeatureVector([x] * size, (0.0, 0.0, 1.0), size == 37,
                                  OrientationMode.WRIST_STANDARD)

    def test_calibrated_mode_abstains_on_uncalibrated_winner(self):
        v = self._schema_fixture
        model = TitanPrototypeBundle([0.0], [1.0], [1.0], [0.0], {
            "A": [TitanPrototype([-1.0], [-1.0], (0.0, 0.0, 1.0))],
            "B": [TitanPrototype([1.0], [1.0], (0.0, 0.0, 1.0))],
        }, 0.08, 0.0, 1)
        for n in (0, 2, 3):
            with self.subTest(n=n):
                rows = [("A", v(x)) for x in (-1.0, -1.1, -0.9)]
                rows += [("B", v(x)) for x in (1.0, 1.1, 0.9)[:n]]
                bundle = calibrate_titan_classifier(model, rows, ood_rows=[v(8.0)])
                pred = score_titan_classifier(v(8.0), bundle)
                self.assertEqual(pred.top_label, "B")
                self.assertIsNone(pred.accepted_label)
                self.assertEqual(pred.rejected_reason, "uncalibrated_class" if n < 3 else "low_similarity")
                self.assertEqual(score_titan_classifier(v(8.0), bundle,
                                                        use_calibrated_limits=False).accepted_label, "B")

    def test_mixed_sensor_shapes_reject_in_both_orders(self):
        v = self._schema_fixture
        for a, b in ((29, 37), (37, 29)):
            with self.subTest(a=a, b=b):
                self.assertFalse(fit_titan_classifier({"A": [v(-1.0, a)], "B": [v(1.0, b)]}).prototypes)
                fit = fit_titan_classifier({"A": [v(-1.0, a)], "B": [v(1.0, a)]})
                pred = score_titan_classifier(v(1.0, b), fit, use_calibrated_limits=False)
                self.assertIsNone(pred.accepted_label)
                self.assertEqual(pred.rejected_reason, "feature_schema_mismatch")

    def test_taxonomy_mapping_and_family_hierarchy(self):
        self.assertEqual(SPORT_TO_FAMILY[TitanSportSublabel.ELLIPTICAL], TitanActivityFamily.CYCLIC_CARDIO)
        self.assertEqual(SPORT_TO_FAMILY[TitanSportSublabel.RUNNING], TitanActivityFamily.LOCOMOTION)
        self.assertEqual(SPORT_TO_FAMILY[TitanSportSublabel.STRENGTH_TRAINING], TitanActivityFamily.STRENGTH_TRAINING)
        self.assertEqual(SPORT_TO_FAMILY[TitanSportSublabel.UNKNOWN], TitanActivityFamily.UNKNOWN)
        self.assertEqual(EXPORT_ACTIVITY_TAXONOMY["spin"], TitanSportSublabel.INDOOR_CYCLING)
        self.assertEqual(EXPORT_ACTIVITY_TAXONOMY["strength trainer"], TitanSportSublabel.STRENGTH_TRAINING)

    def test_gym_feature_dimensions_and_finite_golden_contract(self):
        ax, ay, az, gx, gy, gz = _synth_imu(
            gx_mean=-0.94, gy_mean=0.29, gz_mean=0.10, amp_x=0.32, amp_y=0.06, amp_z=0.04, gyro_amp=26.0
        )
        fv6 = extract_titan_gym_features(ax, ay, az, gx, gy, gz, sample_rate_hz=50.0)
        fv3 = extract_titan_gym_features(ax, ay, az, sample_rate_hz=50.0)
        self.assertEqual(len(fv6.features), 37)
        self.assertEqual(len(fv3.features), 29)
        self.assertTrue(fv6.has_gyro)
        self.assertFalse(fv3.has_gyro)
        self.assertTrue(all(math.isfinite(x) for x in fv6.features))
        self.assertTrue(all(math.isfinite(x) for x in fv3.features))
        # Accel-only prefix matches 6-axis prefix identically when orientation mode matches
        self.assertEqual(fv6.features[:29], fv3.features)
        # Golden parity pins shared with Swift XCTest TitanActivityIntelligenceTests
        # Complete 37-D vector (every dimension), not just head/tail.
        self.assertEqual(len(fv6.features), len(GOLDEN_GYM_37))
        for got, exp in zip(fv6.features, GOLDEN_GYM_37):
            self.assertAlmostEqual(got, exp, places=8)

    def test_mount_invariant_sign_and_axis_flip_invariance(self):
        ax, ay, az, gx, gy, gz = _synth_imu(
            gx_mean=0.82, gy_mean=-0.48, gz_mean=-0.10, amp_x=0.24, amp_y=0.22, amp_z=0.08, gyro_amp=65.0
        )
        fv_orig = extract_titan_gym_features(
            ax, ay, az, gx, gy, gz, sample_rate_hz=50.0, orientation_mode=OrientationMode.MOUNT_INVARIANT
        )
        fv_flip = extract_titan_gym_features(
            [-v for v in ax], [-v for v in ay], az, [-v for v in gx], [-v for v in gy], gz,
            sample_rate_hz=50.0, orientation_mode=OrientationMode.MOUNT_INVARIANT,
        )
        for a, b in zip(fv_orig.features, fv_flip.features):
            self.assertAlmostEqual(a, b, places=6)

    def test_kmedoids_cardinality_strictly_bounded(self):
        samples = []
        for idx in range(11):
            ax, ay, az, gx, gy, gz = _synth_imu(
                gx_mean=-0.9 + 0.01 * idx, gy_mean=0.25, gz_mean=0.1,
                amp_x=0.25 + 0.01 * idx, amp_y=0.05, amp_z=0.04, gyro_amp=25.0 + idx, freq_hz=0.40 + 0.01 * idx
            )
            samples.append(extract_titan_gym_features(ax, ay, az, gx, gy, gz, sample_rate_hz=50.0))
        for k_cap in (1, 3, 4, 8):
            bundle = fit_titan_classifier({"shoulder_press": samples}, k_per_class=k_cap)
            self.assertEqual(len(bundle.prototypes["shoulder_press"]), k_cap)
            self.assertLessEqual(len(bundle.prototypes["shoulder_press"]), k_cap)
        bundle_small = fit_titan_classifier({"shoulder_press": samples[:3]}, k_per_class=8)
        self.assertEqual(len(bundle_small.prototypes["shoulder_press"]), 3)

    def test_fitter_edge_cases_empty_invalid_k_and_determinism(self):
        v = self._schema_fixture
        # Empty inputs yield an empty bundle; scoring against it rejects as empty_model
        empty = fit_titan_classifier({})
        self.assertFalse(empty.prototypes)
        self.assertEqual(score_titan_classifier(v(1.0), empty).rejected_reason, "empty_model")
        self.assertFalse(fit_titan_classifier({"A": []}).prototypes)
        # Invalid k (zero/negative) clamps to exactly one prototype per class
        samples = [v(-1.0 + 0.1 * i, 37) for i in range(5)]
        for k in (0, -3):
            with self.subTest(k=k):
                bundle = fit_titan_classifier({"A": samples}, k_per_class=k)
                self.assertEqual(len(bundle.prototypes["A"]), 1)
        # Single-sample class stays bounded at one prototype
        one = fit_titan_classifier({"A": samples[:1]}, k_per_class=4)
        self.assertEqual(len(one.prototypes["A"]), 1)
        # Determinism: repeated fits on identical input produce identical bundles
        self.assertEqual(
            fit_titan_classifier({"A": samples}, k_per_class=3),
            fit_titan_classifier({"A": samples}, k_per_class=3),
        )

    def test_gym_classification_calibration_ood_and_reversible_personalization(self):
        specs = {
            "shoulder_press": (-0.94, 0.29, 0.10, 0.30, 0.06, 0.04, 24.0),
            "squat": (0.15, -0.08, 0.96, 0.08, 0.04, 0.36, 35.0),
            "bicep_curl": (0.62, -0.43, 0.06, 0.38, 0.22, 0.12, 125.0),
        }
        train = {}
        cal = []
        for cls, (mx, my, mz, axa, aya, aza, ga) in specs.items():
            train[cls] = []
            for k in range(5):
                args = _synth_imu(
                    gx_mean=mx, gy_mean=my, gz_mean=mz,
                    amp_x=axa * (0.9 + 0.05 * k), amp_y=aya, amp_z=aza,
                    gyro_amp=ga * (0.9 + 0.04 * k), freq_hz=0.38 + 0.03 * k,
                )
                fv = extract_titan_gym_features(*args, sample_rate_hz=50.0)
                if k < 2:
                    cal.append((cls, fv))
                else:
                    train[cls].append(fv)
                if k == 0:
                    cal.append((cls, fv))  # >=3 cal samples per class

        # OOD extreme jumping spike
        ax_o, ay_o, az_o, gx_o, gy_o, gz_o = _synth_imu(
            gx_mean=0.0, gy_mean=0.0, gz_mean=1.0, amp_x=2.2, amp_y=1.9, amp_z=2.4, gyro_amp=340.0, freq_hz=2.1
        )
        ood_fv = extract_titan_gym_features(ax_o, ay_o, az_o, gx_o, gy_o, gz_o, sample_rate_hz=50.0)

        bundle = calibrate_titan_classifier(
            fit_titan_classifier(train, k_per_class=4, dist_lambda=0.08, gamma_posture=0.45, top_k=3),
            cal,
            ood_rows=[ood_fv],
        )
        for cls, (mx, my, mz, axa, aya, aza, ga) in specs.items():
            test_fv = extract_titan_gym_features(
                *_synth_imu(gx_mean=mx, gy_mean=my, gz_mean=mz, amp_x=axa, amp_y=aya, amp_z=aza, gyro_amp=ga, freq_hz=0.46),
                sample_rate_hz=50.0,
            )
            pred = score_titan_classifier(test_fv, bundle)
            self.assertEqual(pred.accepted_label, cls)
        ood_pred = score_titan_classifier(ood_fv, bundle)
        self.assertIsNone(ood_pred.accepted_label)

        overlay = TitanPersonalizationOverlay(bundle, max_per_class=2)
        self.assertFalse(overlay.record_confirmed_example("squat", cal[0][1], user_confirmed=False))
        self.assertEqual(overlay.total_exemplars(), 0)
        for idx in range(4):
            self.assertTrue(overlay.record_confirmed_example("squat", cal[1][1], user_confirmed=True))
        self.assertEqual(overlay.total_exemplars(), 2)
        overlay.reset_personalization()
        self.assertEqual(overlay.total_exemplars(), 0)

    def test_cardio_feature_contract_and_unknown_discovery(self):
        ax, ay, az, gx, gy, gz = _synth_imu(
            gx_mean=0.2, gy_mean=0.9, gz_mean=0.3, amp_x=0.12, amp_y=0.28, amp_z=0.10, gyro_amp=45.0,
            freq_hz=1.4, hz=10.0, n=100,
        )
        fv = extract_titan_cardio_features(ax, ay, az, gx, gy, gz, sample_rate_hz=10.0)
        self.assertEqual(len(fv.features), 43)
        self.assertTrue(all(math.isfinite(v) for v in fv.features))
        # Golden parity pins shared with Swift XCTest TitanActivityIntelligenceTests
        # Complete 43-D vector (every dimension), not just head/tail.
        self.assertEqual(len(fv.features), len(GOLDEN_CARDIO_43))
        for got, exp in zip(fv.features, GOLDEN_CARDIO_43):
            self.assertAlmostEqual(got, exp, places=8)

        tracker = TitanUnknownDiscoveryTracker(similarity_threshold=0.90, max_clusters=4)
        self.assertIsNone(tracker.observe_unknown_bout(fv, duration_s=120, seen_unix=1000))
        c1 = tracker.observe_unknown_bout(fv, duration_s=240, seen_unix=2000)
        c2 = tracker.observe_unknown_bout(fv, duration_s=240, seen_unix=2600)
        self.assertIsNotNone(c1)
        self.assertEqual(c1.cluster_id, c2.cluster_id)
        self.assertEqual(c2.count, 2)

    def test_invalid_active_confidence_cannot_consume_or_confirm_a_window(self):
        for bad in (float("nan"), float("inf"), -0.1, 1.1):
            with self.subTest(confidence=bad):
                fsm = TitanMultisportStateMachine()
                window = dict(window_start_unix=123, window_end_unix=200, active=True)
                state = fsm.step(**window, sport=TitanSportSublabel.RUNNING, confidence=bad)
                self.assertEqual(state, LifecycleState.STATIONARY_REST)
                fsm.step(**window, sport=TitanSportSublabel.ROWING, confidence=0.9)
                segments = fsm.finalize()
                self.assertEqual([(s.sport, s.confidence) for s in segments],
                                 [(TitanSportSublabel.ROWING, 0.9)])

    def test_multisport_state_machine_gap_isolation_and_alternating_transition_stability(self):
        fsm = TitanMultisportStateMachine(confirm_active_s=60, pause_grace_s=60, max_gap_s=90, transition_confirm_s=60)
        # 1) Alternating elliptical/rowing labels during steady active bout must NOT force premature transition splits!
        t = 1000
        for step_idx in range(10):
            sp = TitanSportSublabel.ELLIPTICAL if step_idx < 4 else (
                TitanSportSublabel.ROWING if step_idx % 2 == 0 else TitanSportSublabel.ELLIPTICAL
            )
            fsm.step(window_start_unix=t, window_end_unix=t + 29, active=True, sport=sp, confidence=0.90)
            t += 30
        # 2) Long 180s gap must split bout cleanly instead of bridging across missing telemetry
        t += 180
        for _ in range(4):
            fsm.step(window_start_unix=t, window_end_unix=t + 29, active=True, sport=TitanSportSublabel.RUNNING, confidence=0.95)
            t += 30
        segs = fsm.finalize()
        self.assertEqual(len(segs), 2)
        self.assertEqual(segs[0].sport, TitanSportSublabel.ELLIPTICAL)
        self.assertEqual(segs[0].end_unix, 1299)
        self.assertEqual(segs[1].sport, TitanSportSublabel.RUNNING)
        self.assertEqual(segs[1].start_unix, 1480)
        self.assertEqual(fsm.state, LifecycleState.ENDED_WORKOUT)

    def test_multisport_24h_incremental_lifecycle_fixture(self):
        """Deterministic full-day replay: rest -> confirm -> pause/resume -> stable sport
        shift split -> telemetry gap isolation -> unknown discovery -> grace-exceeded end.
        Pins the exact state trajectory and segment boundaries across 86,400 seconds."""

        def build():
            fsm = TitanMultisportStateMachine(
                confirm_active_s=60, pause_grace_s=60, max_gap_s=90, transition_confirm_s=60
            )
            t = 0
            states = []

            def run(n, sport, conf, active=True, dur=30):
                nonlocal t
                for _ in range(n):
                    states.append(fsm.step(
                        window_start_unix=t, window_end_unix=t + dur - 1,
                        active=active, sport=sport, confidence=conf,
                    ))
                    t += dur

            # Six hours at the same cadence as the workout windows.
            run(720, TitanSportSublabel.STATIONARY_REST, 0.90, active=False)
            # Morning run: short window -> ordinary, then candidate, then confirmed
            run(1, TitanSportSublabel.RUNNING, 0.95, dur=10)
            run(1, TitanSportSublabel.RUNNING, 0.95)
            run(1, TitanSportSublabel.RUNNING, 0.95)
            run(1, TitanSportSublabel.RUNNING, 0.95)
            # Pause within grace, then resume
            run(2, TitanSportSublabel.RUNNING, 0.95, active=False)
            run(1, TitanSportSublabel.RUNNING, 0.95)
            run(1, TitanSportSublabel.RUNNING, 0.95)
            # Stable shift to elliptical -> split once transition_confirm_s elapses
            run(1, TitanSportSublabel.ELLIPTICAL, 0.90)
            run(1, TitanSportSublabel.ELLIPTICAL, 0.90)
            # 200s telemetry gap, then unknown discovery, another run, and end
            t += 200
            run(2, TitanSportSublabel.UNKNOWN, 0.20)
            run(1, TitanSportSublabel.RUNNING, 0.90)
            run(1, TitanSportSublabel.RUNNING, 0.90)
            run(3, TitanSportSublabel.RUNNING, 0.90, active=False)
            # Replay the rest of the day; another idle window must return to rest.
            run(2137, TitanSportSublabel.STATIONARY_REST, 0.90, active=False)
            return fsm, states, t

        fsm, states, end_exclusive = build()
        self.assertEqual(end_exclusive, 86_400)
        expected = [LifecycleState.STATIONARY_REST] * 720 + [
            LifecycleState.ORDINARY_MOVEMENT,
            LifecycleState.CANDIDATE_WORKOUT,
            LifecycleState.CONFIRMED_WORKOUT, LifecycleState.CONFIRMED_WORKOUT,
            LifecycleState.TEMPORARY_PAUSE, LifecycleState.TEMPORARY_PAUSE,
            LifecycleState.RESUMED_WORKOUT,
            LifecycleState.CONFIRMED_WORKOUT,
            LifecycleState.TRANSITION_PENDING,
            LifecycleState.CONFIRMED_WORKOUT,
            LifecycleState.UNKNOWN_MOVEMENT, LifecycleState.UNKNOWN_MOVEMENT,
            LifecycleState.CONFIRMED_WORKOUT, LifecycleState.CONFIRMED_WORKOUT,
            LifecycleState.TEMPORARY_PAUSE, LifecycleState.TEMPORARY_PAUSE,
            LifecycleState.ENDED_WORKOUT,
        ] + [LifecycleState.STATIONARY_REST] * 2137
        self.assertEqual(states, expected)
        self.assertEqual(fsm.state, LifecycleState.STATIONARY_REST)
        segs = fsm.finalize()
        self.assertEqual(fsm.state, LifecycleState.ENDED_WORKOUT)
        self.assertEqual(
            [(s.sport, s.start_unix, s.end_unix, s.confirmed_unix) for s in segs],
            [
                (TitanSportSublabel.RUNNING, 21_600, 21_819, 21_669),
                (TitanSportSublabel.ELLIPTICAL, 21_820, 21_879, 21_879),
                (TitanSportSublabel.RUNNING, 22_080, 22_199, 22_169),
            ],
        )
        self.assertEqual(segs[0].family, TitanActivityFamily.LOCOMOTION)
        self.assertEqual(segs[1].family, TitanActivityFamily.CYCLIC_CARDIO)
        self.assertEqual(segs[2].family, TitanActivityFamily.LOCOMOTION)
        # Determinism covers every state as well as the final segments.
        fsm2, states2, end2 = build()
        self.assertEqual(end2, end_exclusive)
        self.assertEqual(states2, states)
        self.assertEqual(fsm2.finalize(), segs)

    def test_v2_golden_parity_bundle_stage_e_and_hard_negatives(self):
        ax_c = [0.18 * math.sin(2 * math.pi * 1.15 * i / 25.0) + 0.05 for i in range(125)]
        ay_c = [0.95 + 0.22 * math.cos(2 * math.pi * 1.15 * i / 25.0) for i in range(125)]
        az_c = [0.22 * math.sin(2 * math.pi * 2.30 * i / 25.0) - 0.12 for i in range(125)]
        gx_c = [55.0 * math.cos(2 * math.pi * 1.15 * i / 25.0) for i in range(125)]
        gy_c = [22.0 * math.sin(2 * math.pi * 1.15 * i / 25.0) for i in range(125)]
        gz_c = [-18.0 * math.cos(2 * math.pi * 1.15 * i / 25.0) for i in range(125)]
        fv_c = extract_titan_cardio_features_v2(ax_c, ay_c, az_c, gx_c, gy_c, gz_c, sample_rate_hz=25.0)
        self.assertEqual(len(fv_c.features), 48)
        golden_c48 = [
            0.99109539, 0.11966692, 0.05839319, 0.66953152, 0.22642342, 0.14457834, 0.1830979,
            0.61215344, 0.03783512, 1.20206553, 0.00495377, 0.6054895, 0.01201612, -1.46141257,
            0.0, 1.2, 0.25746433, 0.01047487, 0.95516763, 0.0291321, 4.6, 0.18292724, 0.00026915,
            0.01563121, 0.97928949, -0.62170843, -0.84397654, 0.73443015, -0.54423859, -0.18363222,
            0.87498268, 0.44, 0.41400036, 3.80403757, 0.36257953, 0.93195283, 2.10814239, 1.34984066,
            0.10508757, 0.1539612, -0.02588812, 1.72691456, 0.02990472, 2.4, 0.00060281, 0.03167522,
            0.92923733, 0.88969244,
        ]
        for got, exp in zip(fv_c.features, golden_c48):
            self.assertAlmostEqual(got, exp, places=7)

        # MEMS gyroscope DC zero-rate offset invariance (+65 / -42 / +18 dps)
        fv_c_bias = extract_titan_cardio_features_v2(
            ax_c, ay_c, az_c,
            [v + 65.0 for v in gx_c],
            [v - 42.0 for v in gy_c],
            [v + 18.0 for v in gz_c],
            sample_rate_hz=25.0,
        )
        for got, exp in zip(fv_c_bias.features, fv_c.features):
            self.assertAlmostEqual(got, exp, places=10)

        # Accel-only fallback must never fabricate gyro channels
        fv_ca = extract_titan_cardio_features_v2(ax_c, ay_c, az_c, sample_rate_hz=25.0)
        self.assertEqual(len(fv_ca.features), 33)
        self.assertFalse(fv_ca.has_gyro)
        for got, exp in zip(fv_ca.features, golden_c48[:33]):
            self.assertAlmostEqual(got, exp, places=7)

        ax_g = [0.12 + 0.28 * math.sin(2 * math.pi * 0.5 * i / 50.0) for i in range(600)]
        ay_g = [-0.90 + 0.22 * math.cos(2 * math.pi * 0.5 * i / 50.0) for i in range(600)]
        az_g = [0.15 + 0.18 * math.sin(2 * math.pi * 0.5 * i / 50.0) for i in range(600)]
        gx_g = [110.0 * math.sin(2 * math.pi * 0.5 * i / 50.0) for i in range(600)]
        gy_g = [25.0 * math.cos(2 * math.pi * 0.5 * i / 50.0) for i in range(600)]
        gz_g = [15.0 * math.sin(2 * math.pi * 0.5 * i / 50.0) for i in range(600)]
        fv_g = extract_titan_gym_features_v2(
            ax_g, ay_g, az_g, gx_g, gy_g, gz_g, sample_rate_hz=50.0, orientation_mode=OrientationMode.WRIST_STANDARD
        )
        self.assertEqual(len(fv_g.features), 55)
        golden_g_tail = [
            0.9980687, 0.66338161, 0.786046, 1.98, 0.79773222, 1.98,
            0.16426649, 0.06781006, 0.2558042, 0.87228427, 0.41675456, 0.79784464,
            1.98, 0.95455075, 0.41067594, 0.64383023, 0.0, 0.8853681,
        ]
        for got, exp in zip(fv_g.features[37:], golden_g_tail):
            self.assertAlmostEqual(got, exp, places=7)

        fv_ga = extract_titan_gym_features_v2(ax_g, ay_g, az_g, sample_rate_hz=50.0)
        self.assertEqual(len(fv_ga.features), 37)
        self.assertFalse(fv_ga.has_gyro)

        bundle = load_default_titan_v2_bundle()
        self.assertIsNotNone(bundle)
        assert bundle is not None and bundle.cardio_6axis is not None and bundle.gym_6axis is not None
        pc = score_titan_forest_v2(fv_c, bundle.cardio_6axis)
        self.assertEqual(pc.top_label, "walking")
        self.assertAlmostEqual(pc.probability, 0.45370455, places=5)
        self.assertAlmostEqual(pc.z_rms, 1.83921937, places=4)
        self.assertEqual(len(pc.top_candidates), 3)
        self.assertIsNotNone(pc.all_probabilities)
        assert pc.all_probabilities is not None
        self.assertAlmostEqual(sum(pc.all_probabilities.values()), 1.0, places=2)
        # Accel-only inference runs natively without synthetic gyro
        self.assertIsNotNone(bundle.cardio_accel)
        assert bundle.cardio_accel is not None
        self.assertEqual(len(score_titan_forest_v2(fv_ca, bundle.cardio_accel).top_candidates), 3)

        pg = score_titan_forest_v2(fv_g, bundle.gym_6axis)
        self.assertEqual(pg.top_label, "dumbbell_row")
        self.assertAlmostEqual(pg.probability, 0.20011111, places=5)

        reps, rmeta = count_reps_physics_v2(ax_g, ay_g, az_g, gx_g, gy_g, gz_g, hz=50.0, exercise_hint="bicep_curl")
        self.assertEqual(reps, 6)
        self.assertEqual(rmeta["channel"], "theta_g")
        self.assertTrue(rmeta["is_periodic_set"])
        # Stage E rep counting must also remain invariant under constant gyro DC offset
        reps_b, _ = count_reps_physics_v2(
            ax_g, ay_g, az_g,
            [v + 55.0 for v in gx_g],
            [v - 40.0 for v in gy_g],
            [v + 25.0 for v in gz_g],
            hz=50.0,
            exercise_hint="bicep_curl",
        )
        self.assertEqual(reps_b, 6)

        # Hard negative: sparse daily reach spikes must NOT trigger gym sets or false daily strength workouts
        n_hn = 1500
        hn_ax = [0.05 + (0.45 if i % 197 < 6 else 0.0) for i in range(n_hn)]
        hn_ay = [0.98 - (0.30 if i % 197 < 6 else 0.0) for i in range(n_hn)]
        hn_az = [0.10 + (0.25 if i % 241 < 5 else 0.0) for i in range(n_hn)]
        hn_gx = [90.0 if i % 197 < 6 else 2.0 for i in range(n_hn)]
        hn_gy = [30.0 if i % 241 < 5 else 1.5 for i in range(n_hn)]
        hn_gz = [20.0 if i % 197 < 6 else 1.0 for i in range(n_hn)]
        self.assertEqual(analyze_gym_session(hn_ax, hn_ay, hn_az, hn_gx, hn_gy, hn_gz, sample_rate_hz=50.0).sets, [])

        q_ok, q_reason, _ = assess_r21_window_quality_v2(ax_c, ay_c, az_c, accel_rail_samples=5)
        self.assertFalse(q_ok)
        self.assertEqual(q_reason, "sensor_rail_saturated")

        # Hard negative continuous desk/daily arm bursts at low HR must emit 0 false strength sessions
        v18_hn = [
            V18Sample(
                header=RecordHeader(version=18, flags=0, record_index=50_000 + u, unix=50_000 + u, subsec_q15=0),
                heart_rate=(64 if u < 180 else 86),
                rr_intervals_ms=[700],
                dynamic_accel_g=(0.01 if u < 180 else (0.14 if u % 17 == 0 else 0.03)),
                gravity_g=(0.1, 0.9, 0.2),
                step_motion_counter=0,
                activity_class=0,
            )
            for u in range(420)
        ]
        r21_hn = [R21SecondSummary(50_000 + u, 0.02 if u < 180 else (0.22 if u % 17 == 0 else 0.04), 25.0 if u >= 180 else 2.0) for u in range(420)]
        self.assertEqual(detect_continuous_workouts(v18_hn, r21_summaries=r21_hn, resting_hr=62.0), [])

        hmm = TitanCausalHMMFilter(["walking", "running", "rest"], stay_prob=0.88)
        s1 = hmm.step({"walking": 0.85, "running": 0.10, "rest": 0.05})
        s2 = hmm.step({"walking": 0.80, "running": 0.15, "rest": 0.05})
        self.assertGreater(s2["walking"], s1["walking"])

    def test_v2_ble_gap_contiguous_extraction_and_cross_midnight(self):
        # Construct a 30s window with a BLE gap between seconds [0..5] and [10..16] (6s + 7s contiguous runs);
        # _extract_window_raw_imu must pick the trailing contiguous run (7s -> 175 samples @ 25Hz), never stitching across the gap.
        base_u = 1_796_860_790  # crosses UTC midnight
        win_v18 = [
            V18Sample(
                header=RecordHeader(version=18, flags=0x80, record_index=u, unix=base_u + u, subsec_q15=0),
                heart_rate=132,
                rr_intervals_ms=[450],
                dynamic_accel_g=0.14,
                gravity_g=(0.1, -0.95, 0.2),
                step_motion_counter=u * 2,
                activity_class=1,
            )
            for u in list(range(0, 6)) + list(range(10, 17))
        ]
        r21_map = {
            s.unix: IMUBuffer(
                header=RecordHeader(version=21, flags=0x80, record_index=s.unix, unix=s.unix, subsec_q15=0),
                accel_g=[(0.0, -1.0, 0.0)] * 100,
                gyro_dps=[(0.0, 0.0, 0.0)] * 100,
                accel_rail_sample_count=0,
                gyro_rail_sample_count=0,
            )
            for s in win_v18
        }
        raw = _extract_window_raw_imu(win_v18, r21_map, target_hz=25.0)
        self.assertIsNotNone(raw)
        assert raw is not None
        self.assertEqual(len(raw[0]), 7 * 25)
        # Disjoint <4s fragments across repeated packet drops must cleanly return None rather than aliasing
        frag_v18 = [win_v18[0], win_v18[1], win_v18[6], win_v18[7]]
        self.assertIsNone(_extract_window_raw_imu(frag_v18, r21_map, target_hz=25.0))

        # Cross-midnight workout continuity + duplicate record suppression
        pre_u = 86_400 * 20_000 - 120  # 120s before UTC midnight
        stream = [
            V18Sample(
                header=RecordHeader(version=18, flags=0x80, record_index=i, unix=pre_u - 240 + i, subsec_q15=0),
                heart_rate=60,
                rr_intervals_ms=[950],
                dynamic_accel_g=0.01,
                gravity_g=(0.0, -1.0, 0.0),
                step_motion_counter=0,
                activity_class=0,
            )
            for i in range(240)
        ]
        walk_part = [
            V18Sample(
                header=RecordHeader(version=18, flags=0x80, record_index=300 + i, unix=pre_u + i, subsec_q15=0),
                heart_rate=118,
                rr_intervals_ms=[510],
                dynamic_accel_g=0.14,
                gravity_g=(0.1, -0.95, 0.2),
                step_motion_counter=int(i * 1.6),
                activity_class=1,
            )
            for i in range(300)
        ]
        # Inject duplicate unix timestamps with stale record_index before newer record_index
        dup_part = [walk_part[10]] + walk_part
        sessions = detect_continuous_workouts(stream + dup_part, resting_hr=60.0)
        self.assertEqual(len(sessions), 1)
        self.assertLess(sessions[0].start_unix, pre_u + 120)
        self.assertGreater(sessions[0].end_unix, pre_u + 120)

        # Stationary-handlebar indoor cycling with MEMS gyro DC bias and missing spectral bin (scpm=None)
        cyc_a = [(0.04 * math.sin(2 * math.pi * 4.0 * (j / 25.0)), -0.96 + 0.03 * math.sin(2 * math.pi * 1.0 * (j / 25.0)), 0.26) for j in range(25)]
        cyc_g = [(62.0 + 3.5 * math.cos(2 * math.pi * 1.0 * (j / 25.0)), -38.0 + 2.0 * math.sin(2 * math.pi * 4.0 * (j / 25.0)), 14.0) for j in range(25)]
        cyc_u = 1_796_900_000
        v18_cyc = [
            V18Sample(
                header=RecordHeader(version=18, flags=0x80, record_index=i, unix=cyc_u + i, subsec_q15=0),
                heart_rate=(60 if i < 240 else 128),
                rr_intervals_ms=[1000 if i < 240 else 468],
                dynamic_accel_g=(0.01 if i < 240 else 0.05),
                gravity_g=(0.04, -0.96, 0.26),
                step_motion_counter=0,
                activity_class=0,
            )
            for i in range(480)
        ]
        r21_cyc = {
            cyc_u + i: IMUBuffer(
                header=RecordHeader(version=21, flags=0x80, record_index=i, unix=cyc_u + i, subsec_q15=0),
                accel_g=([(0.0, -1.0, 0.0)] * 25 if i < 240 else cyc_a),
                gyro_dps=([(62.0, -38.0, 14.0)] * 25 if i < 240 else cyc_g),
                accel_rail_sample_count=0,
                gyro_rail_sample_count=0,
            )
            for i in range(480)
        }
        cyc_sess = detect_continuous_workouts(v18_cyc, r21_raw_by_unix=r21_cyc, resting_hr=60.0)
        self.assertEqual(len(cyc_sess), 1)
        self.assertEqual(cyc_sess[0].sport, SportKind.INDOOR_CYCLING)


if __name__ == "__main__":
    unittest.main()
