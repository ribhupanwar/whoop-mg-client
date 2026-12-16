"""Regression tests for the offline pairwise cycling veto."""

import unittest

from tools.activity_cycling_elliptical_guard import SEGMENTS, fit_cycling_veto, report
from tools.activity_dsads_cardio_confusions import SEGMENTS as CONFUSION_SEGMENTS, Score, Window
from tools.activity_dsads_cardio_pilot import SEGMENTS as PILOT_SEGMENTS
from tools.activity_elliptical_gate import SEGMENTS as ELLIPTICAL_SEGMENTS


class CyclingVetoTests(unittest.TestCase):
    def test_fixed_segments_do_not_reuse_earlier_windows(self):
        earlier = {*PILOT_SEGMENTS, *CONFUSION_SEGMENTS, *ELLIPTICAL_SEGMENTS, 21, 51}
        self.assertEqual(len(SEGMENTS), 12)
        self.assertFalse(set(SEGMENTS) & earlier)

    def make_review(self):
        training = [Window(1, activity, (1000 * activity,) * 16 + (value,) * 16)
                    for activity, value in ((14, 0), (15, 2), (16, -2)) for _ in range(5)]
        return fit_cycling_veto(training)

    def test_both_bike_postures_and_ties_veto_new_elliptical_only(self):
        review = self.make_review()
        for value in (1, -1, 2, -2):
            window = Window(2, 14, (0,) * 16 + (value,) * 16)
            self.assertEqual(review(window, "unknown", "elliptical"), "unknown")
            self.assertEqual(review(window, "elliptical", "elliptical"), "elliptical")
            self.assertEqual(review(window, "cycling", "cycling"), "cycling")
            self.assertEqual(review(window, "rowing", "rowing"), "rowing")
            self.assertEqual(review(window, "unknown", "unknown"), "unknown")

    def test_inference_uses_native_rate_features_independently_of_label(self):
        review = self.make_review()
        for activity in (13, 14, 15, 16, 17):
            row = Window(2, activity, (2000,) * 16 + (0,) * 16)
            self.assertEqual(review(row, "unknown", "elliptical"), "elliptical")

    def test_cycling_errors_cannot_be_offset_by_other_target_errors(self):
        elliptical = Score(14, "elliptical", "elliptical", 0.1, 0.9)
        cycling = Score(15, "cycling", "elliptical", 0.1, 0.9)
        rowing = Score(17, "rowing", "elliptical", 0.1, 0.9)
        baseline = [(elliptical, "unknown"), (cycling, "unknown"), (rowing, "elliptical")]
        replacement = [(elliptical, "elliptical"), (cycling, "elliptical"), (rowing, "unknown")]
        guarded = [(elliptical, "elliptical"), (cycling, "unknown"), (rowing, "unknown")]
        result = report({1: {"v2_refit": baseline, "replacement": replacement, "cycling_veto": guarded}},
                        elliptical_activity=14, cycling_activities=(15, 16))
        self.assertFalse(result["pooled"]["replacement"]["passes_dataset_criteria"])
        self.assertTrue(result["pooled"]["cycling_veto"]["passes_dataset_criteria"])


if __name__ == "__main__":
    unittest.main()
