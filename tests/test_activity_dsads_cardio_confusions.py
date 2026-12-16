"""Regression tests for DSADS calibration and independent REALDISP parsing."""

from collections import Counter
from dataclasses import replace
import unittest

from tools.activity_dsads_cardio_confusions import (
    Score, SUBJECTS, Window, build_ranker, calibrate, fit_limits, predict, split,
)
from tools.activity_realdisp_cardio_transfer import read_windows


class CardioConfusionTests(unittest.TestCase):
    def test_calibration_excludes_equal_margin_negative_and_fails_closed(self):
        scores = [Score(14, "elliptical", "elliptical", 1, margin)
                  for margin in (0.2, 0.3, 0.4)]
        negative = Score(13, "unknown", "elliptical", 1, 0.3)
        limits = fit_limits([*scores, negative])
        self.assertEqual(limits, {"elliptical": (1, 0.4)})
        self.assertEqual(predict(negative, limits), "unknown")
        self.assertEqual(predict(scores[-1], limits), "elliptical")
        self.assertEqual(fit_limits(scores[:2]), {})

    def test_stepper_nearest_exemplar_can_only_abstain(self):
        rows = [Window(1, activity, (value,)) for activity, value in
                ((14, 2), (15, 0), (16, 1), (17, 4), (13, 2.5))]
        score = build_ranker(rows, 1, True, True)(rows[-1])
        self.assertEqual(score.top, "stepper")
        self.assertEqual(predict(score, {"elliptical": (10, 0)}), "unknown")

    def test_bike_subtypes_share_one_ranked_label(self):
        training = [Window(1, activity, (value,)) for activity, value in
                    ((14, 5), (15, 0), (16, 0), (17, 10))]
        score = build_ranker(training, 1, False, True)(Window(2, 15, (0,)))
        self.assertEqual(score.top, "cycling")
        self.assertEqual(score.margin, 1)

    def test_test_subject_features_cannot_change_calibration(self):
        rows = [Window(subject, activity, (float(activity), float(index)))
                for subject in SUBJECTS for activity in (13, 14, 15, 16, 17)
                for index in range(3)]
        for test_subject in SUBJECTS:
            training, calibration, test = split(rows, test_subject)
            self.assertEqual(len({row.subject for row in training}), 5)
            self.assertEqual(len({row.subject for row in calibration}), 2)
            self.assertEqual({row.subject for row in test}, {test_subject})
            fit = calibrate(training, calibration, (True, True))
            altered = [replace(row, features=(1000, -1000)) if row.subject == test_subject else row
                       for row in rows]
            other_training, other_calibration, _ = split(altered, test_subject)
            refit = calibrate(other_training, other_calibration, (True, True))
            self.assertEqual((fit[0:2], fit[3]), (refit[0:2], refit[3]))

    def test_realdisp_windows_reset_on_gap_or_label_change(self):
        def block(start, n, label):
            for index in range(start, start + n):
                seconds, micros = divmod(index * 20_000, 1_000_000)
                channels = ["1", "2", "3", "4", "5", "6"] + ["ignored"] * 111
                yield " ".join([str(seconds), str(micros), *channels, str(label)])

        lines = [*block(0, 125, 31), *block(126, 125, 31), *block(251, 250, 32),
                 *block(501, 250, 0), *block(751, 250, 13), *block(1001, 250, 33)]
        windows = list(read_windows(lines, 1))
        self.assertEqual(Counter(row.label for row in windows),
                         {"elliptical": 1, "cycling": 1, "unknown": 1})
        self.assertTrue(all(len(row.features) == 32 for row in windows))

    def test_realdisp_rejects_truncated_row(self):
        with self.assertRaisesRegex(ValueError, "120 columns"):
            list(read_windows(["0 0 1"], 1))


if __name__ == "__main__":
    unittest.main()
