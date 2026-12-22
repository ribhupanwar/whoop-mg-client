"""Stream boundaries are different from an observed pause."""
from dataclasses import replace
import math
import unittest
from unittest.mock import patch

from whoop import continuous_activity_intelligence as continuous
from whoop.gym_exercise_intelligence import analyze_gym_session
from whoop.records import IMUBuffer, RecordHeader, V18Sample
from whoop.titan_activity_intelligence import (
    LifecycleState, TitanCausalHMMFilter, TitanMultisportStateMachine, TitanPrediction, TitanSportSublabel,
)


def sample(t, index=None):
    return V18Sample(
        header=RecordHeader(18, 128, t if index is None else index, t, 0),
        heart_rate=125, dynamic_accel_g=0.14, activity_class=1, step_motion_counter=t * 2,
    )


def block(t):
    return IMUBuffer(
        header=RecordHeader(21, 128, t, t, 0),
        accel_g=[(0.0, -1.0, 0.0)] * 100, gyro_dps=[(0.0, 0.0, 0.0)] * 100,
    )


class TitanStreamContinuityTests(unittest.TestCase):
    def test_no_stale_tail_or_partial_packet(self):
        rows = [sample(i) for i in range(10)]
        for i in (6, 9):
            original = block(i)
            for packet in (None, block(i + 1), replace(original, accel_g=original.accel_g[:99]),
                           replace(original, header=replace(original.header, subsec_q15=32768))):
                raw = {t: block(t) for t in range(10) if t != i}
                if packet:
                    raw[i] = packet
                with self.subTest(i=i, missing=packet is None):
                    self.assertIsNone(continuous._extract_window_raw_imu(rows, raw))

    def test_index_wrap_q15_and_degraded_gyro(self):
        rows = [sample(i) for i in range(10)]
        raw = {t: block(t) for t in range(10)}
        for i, rec in raw.items():
            raw[i] = replace(rec, header=replace(rec.header, record_index=(i - 5) % 2**32))
        self.assertEqual(len(continuous._extract_window_raw_imu(rows, raw)[0]), 250)
        for changes in (dict(record_index=100), dict(subsec_q15=327)):
            modified = dict(raw)
            modified[5] = replace(raw[5], header=replace(raw[5].header, **changes))
            self.assertEqual(len(continuous._extract_window_raw_imu(rows, modified)[0]), 100)
        raw[9] = replace(raw[9], gyro_dps=raw[9].gyro_dps[:99])
        self.assertEqual(continuous._extract_window_raw_imu(rows, raw)[3:6], (None, None, None))

    def test_missing_second_or_restarted_index_never_confirms_two_short_bouts(self):
        for suffix in ([sample(i + 1) for i in range(75, 150)],
                       [sample(i, i - 75) for i in range(75, 150)]):
            rows = [sample(t) for t in range(75)] + suffix
            self.assertEqual(continuous.detect_continuous_workouts(rows), [])

    def test_explicit_reconnection_restarts_grid_even_with_seamless_counters(self):
        rows = [sample(t) for t in range(265)]
        self.assertEqual(continuous.detect_continuous_workouts(rows, reconnect_unix={131}),
                         continuous.detect_continuous_workouts(rows[:131])
                         + continuous.detect_continuous_workouts(rows[131:]))

    def test_hmm_restarts_between_observations_even_with_dense_r18(self):
        rows = [sample(t) for t in range(120)]
        original = TitanCausalHMMFilter.step
        priors = []

        def observe(hmm, probabilities):
            priors.append(tuple(hmm._log_post))
            return original(hmm, probabilities)

        raw = {t: block(t) for t in range(120) if t != 36}
        # Control the observation so the OOD gate on a static test vector
        # cannot mask a missing reset or make the continuous control pass.
        pred = TitanPrediction("walking", "walking", .9, .8, .9, 1., None,
                               all_probabilities={"walking": .9, "running": .1})
        with patch.object(TitanCausalHMMFilter, "step", observe), patch.object(
            continuous, "score_titan_forest_v2", return_value=pred
        ):
            continuous.detect_continuous_workouts(rows, r21_raw_by_unix=raw)
        self.assertGreaterEqual(len(priors), 3)
        self.assertEqual(priors[0], priors[1])
        self.assertNotEqual(priors[1], priors[2])

    def test_alternating_challengers_cannot_pool_transition_time(self):
        original = continuous._score_window

        def alternate(w, *args):
            row = original(w, *args)
            t = w[0].unix
            kind = continuous.SportKind.WALKING
            if 150 <= t < 270:
                kind = continuous.SportKind.RUNNING if t % 30 else continuous.SportKind.ROWING
            return (kind, *row[1:])

        with patch.object(continuous, "_score_window", alternate):
            sessions = continuous.detect_continuous_workouts([sample(i) for i in range(450)])
        self.assertEqual([(x.sport, x.start_unix, x.end_unix) for x in sessions],
                         [(continuous.SportKind.WALKING, 0, 449)])

    def test_native_short_gyro_cannot_be_reinterpreted_after_decimation(self):
        flat = [0.] * 2000
        gravity = [-1.] * 2000
        short = [150 * math.sin(i * math.pi / 100) for i in range(1000)]
        result = continuous.count_reps_physics_v2(flat, gravity, flat, short, short, short, hz=100)
        self.assertEqual(result, continuous.count_reps_physics_v2(flat, gravity, flat, hz=100))
        self.assertFalse(result[1]["is_periodic_set"])

    def test_truncated_axis_cannot_change_the_session_route_mid_set(self):
        flat = [0.] * 2000
        motion = [1 + .55 * math.sin(i * math.pi / 100) for i in range(2000)]
        accel = analyze_gym_session(flat, motion, flat)
        self.assertTrue(accel.sets)
        self.assertEqual(analyze_gym_session(flat, motion, flat, flat, flat[:1], flat), accel)
        self.assertFalse(analyze_gym_session(flat, motion[:-1], flat).sets)

    def test_incremental_gap_pause_and_replayed_windows(self):
        fsm = TitanMultisportStateMachine(confirm_active_s=60, transition_confirm_s=60)
        run, walk = TitanSportSublabel.RUNNING, TitanSportSublabel.WALKING

        def feed(t, sport=run, active=True, reconnect=False):
            return fsm.step(window_start_unix=t, window_end_unix=t + 29, active=active,
                            sport=sport, confidence=.875, reconnected=reconnect)

        for t in (0, 0, 15, 46):
            self.assertEqual(feed(t), LifecycleState.CANDIDATE_WORKOUT)
        self.assertEqual(feed(76), LifecycleState.CONFIRMED_WORKOUT)
        self.assertEqual(feed(106, walk), LifecycleState.TRANSITION_PENDING)
        self.assertEqual(feed(136, walk, False), LifecycleState.TEMPORARY_PAUSE)
        self.assertEqual(feed(166, walk), LifecycleState.TRANSITION_PENDING)
        self.assertEqual(feed(196, reconnect=True), LifecycleState.CANDIDATE_WORKOUT)
        self.assertEqual([(x.start_unix, x.end_unix, x.sport) for x in fsm.finalize()], [(46, 195, run)])

    def test_replayed_reconnect_does_not_repeat_confirmed_segment(self):
        tracker = TitanMultisportStateMachine(confirm_active_s=60)
        for start, end, reconnect in [(0, 29, True), (30, 59, False),
                                      (0, 29, True), (30, 59, False),
                                      (45, 74, True),
                                      (75, 104, True), (105, 134, False)]:
            tracker.step(window_start_unix=start, window_end_unix=end, active=True,
                         sport=TitanSportSublabel.WALKING, confidence=.875, reconnected=reconnect)
        self.assertEqual([(s.start_unix, s.end_unix) for s in tracker.finalize()],
                         [(0, 74), (75, 134)])

    def test_incremental_vote_mean_and_tie_are_stable_on_long_replay(self):
        tracker = TitanMultisportStateMachine(confirm_active_s=60)
        for i in range(2880):
            tracker.step(window_start_unix=i * 30, window_end_unix=i * 30 + 29, active=True,
                         sport=TitanSportSublabel.RUNNING if i == 0 else TitanSportSublabel.WALKING,
                         confidence=.75 if i % 2 == 0 else 1.)
        segments = tracker.finalize()
        self.assertEqual(len(segments), 1)
        self.assertEqual(segments[0].sport, TitanSportSublabel.WALKING)
        self.assertAlmostEqual(segments[0].confidence, (1440 + 1439 * .75) / 2879)
