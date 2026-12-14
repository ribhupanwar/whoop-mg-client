"""Regression tests for the offline temporal confirmation and stream windowing."""

from dataclasses import replace
import unittest

from tools.activity_cycling_elliptical_guard import SEGMENTS as CYCLING_SEGMENTS
from tools.activity_dsads_cardio_confusions import SEGMENTS as CARDIO_SEGMENTS, Score, Window
from tools.activity_dsads_cardio_pilot import SEGMENTS as PILOT_SEGMENTS
from tools.activity_elliptical_gate import SEGMENTS as ELLIPTICAL_SEGMENTS
from tools.activity_temporal_elliptical import (
    SEGMENTS, TimedWindow, confirm_elliptical, dsads_timeline, elliptical_run_delays, read_timeline, report,
)


class TemporalEllipticalTests(unittest.TestCase):
    def test_fresh_dsads_segments_and_explicit_adjacency(self):
        old = {*PILOT_SEGMENTS, *CARDIO_SEGMENTS, *ELLIPTICAL_SEGMENTS, *CYCLING_SEGMENTS, 21, 51}
        self.assertFalse(set(SEGMENTS) & old)
        rows = [Window(1, 14, (1.0,), segment=segment) for segment in (6, 5, 16)]
        timeline = dsads_timeline(rows)
        self.assertEqual([row.motion.segment for row in timeline], [5, 6, 16])
        self.assertEqual([row.joins_previous for row in timeline], [False, True, False])

    def test_current_window_requires_contiguous_previous_evidence_and_never_backfills(self):
        baseline = ["unknown", "unknown", "unknown", "cycling", "rowing", "elliptical", "unknown"]
        rescue = ["elliptical", "elliptical", "elliptical", "cycling", "rowing", "elliptical", "elliptical"]
        continuity = [False, True, False, True, True, True, True]
        self.assertEqual(list(confirm_elliptical(continuity, baseline, rescue)),
                         ["unknown", "elliptical", "unknown", "cycling", "rowing", "elliptical", "elliptical"])

    def test_label_changes_do_not_change_features_or_continuity(self):
        def lines(changed):
            for position in range(750):
                time = (position + (position >= 500)) * 20_000
                seconds, micros = divmod(time, 1_000_000)
                label = 0 if changed and position < 100 else 32
                yield " ".join([str(seconds), str(micros), *(["1"] * 117), str(label)])

        baseline = list(read_timeline(lines(False), 1))
        altered = list(read_timeline(lines(True), 1))
        self.assertEqual([row.motion.activity for row in baseline], [32, 32, 32])
        self.assertEqual([row.motion.activity for row in altered], [0, 32, 32])
        self.assertEqual([row.motion.features for row in baseline], [row.motion.features for row in altered])
        self.assertEqual([row.joins_previous for row in baseline], [False, True, False])
        self.assertEqual([row.joins_previous for row in altered], [False, True, False])

    def test_first_detection_uses_only_current_run_and_counts_missed_runs(self):
        elliptical = Window(1, 32, (), "elliptical")
        unlabelled = replace(elliptical, activity=0, external_label="unknown")
        timeline = [TimedWindow(elliptical, False), TimedWindow(elliptical, True),
                    TimedWindow(unlabelled, True), TimedWindow(elliptical, True)]
        score = Score(32, "elliptical", "elliptical", 0.1, 0.9)
        decisions = {1: {name: [(score, label) for label in ("unknown", "elliptical", "unknown", "unknown")]
                         for name in ("v2_refit", "rescue", "confirmed_rescue")}}
        self.assertEqual(elliptical_run_delays({1: timeline}, decisions)["confirmed_rescue"], [10, None])

    def test_report_includes_episode_counts_without_changing_window_score(self):
        timeline = [TimedWindow(Window(1, 33, (), "cycling"), False),
                    TimedWindow(Window(1, 0, (), "unknown"), True),
                    TimedWindow(Window(1, 32, (), "elliptical"), True)]
        scores = [Score(33, "cycling", "elliptical", 0.1, 0.9),
                  Score(0, "unknown", "elliptical", 0.1, 0.9),
                  Score(32, "elliptical", "elliptical", 0.1, 0.9)]
        decisions = {1: {name: list(zip(scores, ("elliptical", "unknown", "elliptical"), strict=True))
                         for name in ("v2_refit", "rescue", "confirmed_rescue")}}
        result = report({1: timeline}, decisions, elliptical_activity=32,
                        cycling_activities=(33,), stepper_activity=None)["pooled"]["confirmed_rescue"]
        self.assertEqual(result["correct"], 1)
        self.assertEqual(result["wrong_accepted"], 1)
        self.assertEqual(result["episodes"]["elliptical"]["wrong_only_predicted_runs"], 1)
        self.assertEqual(result["episodes"]["elliptical"]["matched_predicted_runs"], 1)
        self.assertEqual(result["episodes"]["cycling"]["detected_truth_runs"], 0)


if __name__ == "__main__":
    unittest.main()
