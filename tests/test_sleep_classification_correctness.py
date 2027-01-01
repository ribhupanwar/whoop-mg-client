"""Reference-only regressions; production authority is SleepStager.swift."""
import math
import unittest
from unittest.mock import patch

from whoop.health import SleepPeriod
from whoop.records import RecordHeader, V18Sample
from whoop import sleep_stage as st

BASE = 1_800_000_000  # absolute 30 s boundary


def sample(second, hr=60, gravity=(0.0, 0.0, 1.0)):
    return V18Sample(RecordHeader(18, 0, second, second, 0), hr, gravity_g=gravity)


def period(start=BASE, seconds=600):
    return SleepPeriod(start_unix=start, end_unix=start + seconds - 1, quiet_fraction=1.0, mean_hr=60)


class SleepClassificationCorrectnessTests(unittest.TestCase):
    def test_missing_middle_is_not_credited_to_either_stage(self):
        samples = [sample(BASE + s) for s in range(600) if not 240 <= s < 360]
        result = st.stage_sleep(samples, period())
        self.assertAlmostEqual(result.total_min, 8.0)
        self.assertTrue(all(seg.end_unix <= BASE + 240 or seg.start_unix >= BASE + 360
                            for seg in result.segments))

    def test_missing_boundaries_are_not_extended(self):
        samples = [sample(BASE + s) for s in range(60, 540)]
        result = st.stage_sleep(samples, period())
        self.assertEqual(result.segments[0].start_unix, BASE + 60)
        self.assertEqual(result.segments[-1].end_unix, BASE + 540)
        self.assertAlmostEqual(result.total_min, 8.0)

    def test_one_hr_per_epoch_is_not_full_coverage(self):
        result = st.stage_sleep([sample(BASE + s) for s in range(0, 600, 30)], period())
        self.assertEqual(result.segments, [])
        self.assertAlmostEqual(result.hr_coverage, 1 / 30)
        self.assertEqual(result.epochs, 0)

    def test_subthreshold_epoch_remains_unclassified_even_if_night_passes(self):
        samples = [sample(BASE + s) for s in range(600) if s >= 30 or s < 14]
        result = st.stage_sleep(samples, period())
        self.assertEqual(result.segments[0].start_unix, BASE + 30)
        self.assertAlmostEqual(result.total_min, 9.5)

    def test_boundary_epochs_are_clipped_and_use_actual_duration(self):
        start = BASE + 7
        feats = st._features(start, start + 60,
                             {s: 60.0 for s in range(start, start + 60)}, {}, {})
        self.assertEqual([f.start for f in feats], [BASE + 7, BASE + 30, BASE + 60])
        self.assertEqual([f.end for f in feats], [BASE + 30, BASE + 60, BASE + 67])
        self.assertAlmostEqual(sum(f.end - f.start for f in feats), 60)

    def test_gravity_discontinuity_is_not_a_measured_jerk(self):
        feats = st._features(BASE, BASE + 30, {BASE + s: 60 for s in range(30)},
                             {BASE: (0.0, 0.0, 1.0), BASE + 29: (1.0, 0.0, 1.0)}, {})
        self.assertEqual(feats[0].jerk_max, 0.0)
        self.assertIsNone(feats[0].move_frac)
        self.assertFalse(st._motion_quiescent(feats[0]))

    def test_hmm_runs_do_not_cross_an_unclassified_epoch(self):
        samples = [sample(BASE + s) for s in range(600) if not 240 <= s < 270]
        lengths = []
        def fake_viterbi(emissions):
            lengths.append(len(emissions))
            return ['light'] * len(emissions)
        with patch.object(st, '_viterbi', side_effect=fake_viterbi):
            result = st.stage_sleep(samples, period())
        self.assertTrue(lengths)
        self.assertEqual(set(lengths), {8, 11})
        self.assertAlmostEqual(result.total_min, 9.5)

    def test_long_partial_night_retains_measured_hour_with_reason(self):
        p = period(seconds=4 * 3600)
        result = st.stage_sleep([sample(BASE + s) for s in range(3600)], p)
        self.assertAlmostEqual(result.total_min, 60.0)
        self.assertAlmostEqual(result.hr_coverage, 0.25)
        self.assertIsNotNone(result.reason)

    def test_fully_observed_window_duration_remains_exact(self):
        p = period(BASE + 7, 600)
        result = st.stage_sleep([sample(p.start_unix + s) for s in range(600)], p)
        self.assertAlmostEqual(result.total_min, 10.0)
        self.assertEqual(result.segments[0].start_unix, p.start_unix)
        self.assertEqual(result.segments[-1].end_unix, p.end_unix + 1)


if __name__ == '__main__':
    unittest.main()
