"""Regression tests for the offline elliptical-only policies."""

import unittest
from unittest.mock import patch

from tools.activity_dsads_cardio_confusions import SEGMENTS as PREVIOUS_SEGMENTS, Score, Window
from tools.activity_dsads_cardio_pilot import SEGMENTS as PILOT_SEGMENTS
from tools.activity_elliptical_gate import POLICIES, SEGMENTS, apply_gate, fit_gates
from tools.activity_realdisp_cardio_transfer import read_windows


class EllipticalGateTests(unittest.TestCase):
    def test_all_source_segments_are_fresh(self):
        self.assertEqual(len(SEGMENTS), 12)
        self.assertFalse(set(SEGMENTS) & {*PREVIOUS_SEGMENTS, *PILOT_SEGMENTS, 21, 51})

    def test_cycling_and_rowing_are_preserved_even_when_elliptical_passes(self):
        score = Score(14, "elliptical", "elliptical", 0.1, 0.9)
        for eligible in POLICIES.values():
            for label in ("cycling", "rowing"):
                self.assertEqual(apply_gate(label, score, (0.5, 0.5), eligible), label)
            self.assertEqual(apply_gate("unknown", score, (0.5, 0.5), eligible), "elliptical")

    def test_stepper_and_ties_cannot_pass_the_elliptical_gate(self):
        for score in (Score(13, "unknown", "stepper", 0.1, 0.9),
                      Score(13, "unknown", "elliptical", 0.1, 0)):
            self.assertEqual(apply_gate("unknown", score, (1, 0), POLICIES["rescue"]), "unknown")

    def test_unusable_timestamps_produce_no_windows(self):
        row = " ".join(["0", "0", *(["1"] * 117), "32"])
        self.assertEqual(list(read_windows([row] * 250, subject=6)), [])

    def test_only_rescue_preserves_baseline_elliptical_without_requalification(self):
        score = Score(14, "elliptical", "elliptical", 0.5, 0.1)
        self.assertEqual(apply_gate("elliptical", score, (0.2, 0.5), POLICIES["rescue"]), "elliptical")
        self.assertEqual(apply_gate("elliptical", score, (0.2, 0.5), POLICIES["replacement"]), "unknown")

    def test_rescue_calibration_uses_abstentions_and_rejects_stepper(self):
        windows = [Window(1, 14, (m,)) for m in (0.2, 0.4, 0.9, 1.0)]
        windows.append(Window(2, 13, (0.5,)))

        def baseline_rank(row):
            return Score(row.activity, row.label, "elliptical", 1, row.features[0])

        def stepper_rank(row):
            return Score(row.activity, row.label, "elliptical", 1, row.features[0])

        with patch("tools.activity_elliptical_gate.build_ranker", return_value=stepper_rank):
            gates = fit_gates([], windows, baseline_rank, {"elliptical": (1, 1)})
        rescue = gates["rescue"]
        self.assertEqual(rescue.k, 1)
        self.assertEqual(rescue.limit, (1, 0.9))
        self.assertEqual(rescue.calibration_correct, 2)
        self.assertEqual(apply_gate("unknown", stepper_rank(windows[-1]), rescue.limit, POLICIES["rescue"]),
                         "unknown")


if __name__ == "__main__":
    unittest.main()
