"""Synthetic checks for the offline episode scorer; no model or hardware."""
import unittest

from tools.activity_episode_metrics import score_episode_streams

E = "elliptical"
C = "cycling"
U = "unknown"


def stream(*pairs):
    return [(i > 0, t, p) for i, (t, p) in enumerate(pairs)]


class EpisodeMetricsTests(unittest.TestCase):
    def test_delayed_start_and_early_end(self):
        result = score_episode_streams([stream((U, U), (E, U), (E, E), (E, U), (U, U))])[E]
        self.assertEqual(result["truth_runs"], 1)
        self.assertEqual(result["detected_truth_runs"], 1)
        self.assertEqual(result["start_error"], {"count": 1, "median_signed_seconds": 5,
                                                  "median_absolute_seconds": 5})
        self.assertEqual(result["end_error"]["median_signed_seconds"], -5)

    def test_gap_and_session_edges_censor_timing(self):
        result = score_episode_streams([[(False, E, E), (False, E, E)], stream((E, E))])[E]
        self.assertEqual(result["truth_runs"], 3)
        self.assertEqual(result["predicted_runs"], 3)
        self.assertEqual(result["start_error"]["count"], 0)
        self.assertEqual(result["end_error"]["count"], 0)

    def test_fragmented_and_merged_runs(self):
        result = score_episode_streams([
            stream((U, U), (E, E), (E, U), (E, E), (U, U)),
            stream((U, U), (E, E), (C, E), (E, E), (U, U)),
        ])[E]
        self.assertEqual(result["truth_runs"], 3)
        self.assertEqual(result["detected_truth_runs"], 3)
        self.assertEqual(result["fragmented_truth_runs"], 1)
        self.assertEqual(result["merged_predicted_runs"], 1)
        self.assertEqual(result["predicted_runs"], 3)
        self.assertEqual(result["wrong_predicted_windows"], 1)
        self.assertEqual(result["start_error"]["count"], 0)
        self.assertEqual(result["end_error"]["count"], 0)

    def test_unscored_is_not_rest_or_known_false_episode(self):
        result = score_episode_streams([
            stream((C, E), (U, U), (None, E), (C, E), (U, U), (None, E)),
            stream((U, U), (E, E), (None, E), (E, E), (U, U)),
        ])[E]
        self.assertEqual(result["wrong_only_predicted_runs"], 1)
        self.assertEqual(result["unmatched_mixed_predicted_runs"], 1)
        self.assertEqual(result["unscored_only_predicted_runs"], 1)
        self.assertEqual(result["unscored_predicted_windows"], 3)
        self.assertEqual(result["merged_predicted_runs"], 1)
        self.assertEqual(result["matched_predicted_runs"], 1)
        self.assertEqual(result["start_error"]["count"], 0)

    def test_missed_workout_and_wrong_sport(self):
        result = score_episode_streams([stream((U, U), (C, E), (U, U))])
        self.assertEqual(result[C]["truth_runs"], 1)
        self.assertEqual(result[C]["detected_truth_runs"], 0)
        self.assertEqual(result[E]["wrong_only_predicted_runs"], 1)

    def test_empty_and_invalid_input(self):
        self.assertEqual(score_episode_streams([[]])[E]["truth_runs"], 0)
        with self.assertRaises(ValueError):
            score_episode_streams([[(True, E, E)]])
        with self.assertRaises(ValueError):
            score_episode_streams([[(False, "typo", E)]])
        with self.assertRaises(ValueError):
            score_episode_streams([[(False, E, None)]])

    def test_unobserved_edge_censors_only_that_edge(self):
        result = score_episode_streams([stream((E, E), (E, E), (U, U))])[E]
        self.assertEqual(result["start_error"]["count"], 0)
        self.assertEqual(result["end_error"]["median_signed_seconds"], 0)


if __name__ == "__main__":
    unittest.main()
