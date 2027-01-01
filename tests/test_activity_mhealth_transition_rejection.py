"""Regression tests for the research-only transition rejection benchmark."""

import math
import unittest

from tools.benchmark_activity_mhealth_stream import Episode
from tools.research_activity_mhealth_transition_rejection import (
    CANDIDATE_ENABLED, motion_rms, periodicity, training_thresholds, veto,
)


def axes_from(series):
    return [list(series), [0.0] * len(series), [0.0] * len(series),
            [0.0] * len(series), [0.0] * len(series), [0.0] * len(series)]


def sine(period=10, amp=1.0, n=100):
    return [amp * math.sin(2 * math.pi * i / period) for i in range(n)]


def stream(rows, label):
    return rows, [Episode(label, rows[0][0], rows[-1][1])]


def window(index, axes):
    return (index * 500, (index + 1) * 500, (1.0, 0.0), axes)


class ResearchGateTests(unittest.TestCase):
    def test_candidate_is_disabled_research_gate(self):
        self.assertFalse(CANDIDATE_ENABLED)


class PeriodicityTests(unittest.TestCase):
    def test_constant_motion_has_no_periodicity(self):
        self.assertEqual(periodicity(axes_from([1.0] * 100)), 0.0)

    def test_cadence_band_sine_is_periodic(self):
        self.assertGreater(periodicity(axes_from(sine(period=10))), 0.9)

    def test_periodicity_is_deterministic(self):
        series = sine(period=7)
        self.assertEqual(periodicity(axes_from(series)), periodicity(axes_from(series)))

    def test_motion_rms_tracks_sample_changes(self):
        self.assertEqual(motion_rms(axes_from([1.0] * 100)), 0.0)
        self.assertAlmostEqual(motion_rms(axes_from([0.0, 2.0] * 50)), 2.0)


class TrainingThresholdTests(unittest.TestCase):
    def test_insufficient_target_windows_fail_closed(self):
        rows = [window(i, axes_from(sine())) for i in range(5)]
        with self.assertRaises(ValueError):
            training_thresholds([stream(rows, "cycling")])

    def test_thresholds_ignore_non_target_windows(self):
        target = [window(i, axes_from(sine())) for i in range(25)]
        base = training_thresholds([stream(target, "cycling")])
        leaked = target + [window(100 + i, axes_from([9.0] * 100)) for i in range(5)]
        again = training_thresholds([stream(target, "cycling"), stream(leaked[25:], "rest")])
        self.assertEqual(base, again)


class StubPolicy:
    def __init__(self, label):
        self.label = label

    def decide(self, vector, domain):
        return self.label


class VetoTests(unittest.TestCase):
    def test_low_periodicity_target_abstains(self):
        rows = [window(0, axes_from([1.0] * 100))]
        out = veto(rows, StubPolicy("cycling"), 0.5)
        self.assertEqual(out, [(0, 500, None, True)])

    def test_periodic_target_is_kept(self):
        rows = [window(0, axes_from(sine(period=10)))]
        out = veto(rows, StubPolicy("cycling"), 0.5)
        self.assertEqual(out, [(0, 500, "cycling", True)])

    def test_non_target_label_passes_through(self):
        rows = [window(0, axes_from([1.0] * 100))]
        out = veto(rows, StubPolicy("rest"), 0.5)
        self.assertEqual(out, [(0, 500, "rest", True)])

    def test_motion_floor_abstains_on_tiny_motion(self):
        rows = [window(0, axes_from(sine(period=10, amp=0.01)))]
        out = veto(rows, StubPolicy("cycling"), 0.5, motion_floor=0.5)
        self.assertEqual(out, [(0, 500, None, True)])

    def test_invalid_vector_stays_invalid(self):
        rows = [(0, 500, None, None)]
        self.assertEqual(veto(rows, StubPolicy("cycling"), 0.5), [(0, 500, None, False)])


if __name__ == "__main__":
    unittest.main()
