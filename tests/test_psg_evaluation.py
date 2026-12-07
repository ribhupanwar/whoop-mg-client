"""Regression tests for offline PSG evaluation, not an accuracy benchmark."""
import json
from pathlib import Path
import tempfile
import unittest

from tools.research.psg_validation.evaluate import (
    align, bootstrap_participants, evaluate, night_metrics,
    read_csv, summarize, validate_split,
)

from tools.research.psg_validation.prepare_sleep_accel import folds, map_stage


def truth(subject, stages, starts=None, quiet=True):
    starts = starts or range(0, len(stages) * 30, 30)
    return {(subject, "night1", t): {"truth": s, "quiet": quiet, "lights_off_s": 0.0}
            for t, s in zip(starts, stages)}


def prediction(subject, stages, starts=None):
    starts = starts or range(0, len(stages) * 30, 30)
    return {(subject, "night1", t): {"prediction": s} for t, s in zip(starts, stages)}


class PSGEvaluationTests(unittest.TestCase):
    def test_missing_predictions_do_not_disappear_from_truth_denominator(self):
        rows = align(truth("A", ["wake", "light", "deep", "rem"]), prediction("A", ["wake", "light"]))
        result = summarize(rows)
        self.assertEqual(result["coverage_on_known_truth"], 0.5)
        self.assertEqual(result["missing_prediction_rows"], 2)
        self.assertEqual(result["classified_only"]["epochs"], 2)
        self.assertEqual(result["abstention_inclusive"]["epochs"], 4)
        self.assertEqual(result["abstention_inclusive"]["per_stage"]["deep"]["recall"], 0)
        self.assertAlmostEqual(result["abstention_inclusive"]["cohen_kappa"], 3 / 7)
        self.assertEqual(result["nights"][0]["durations"]["deep"]["bias_minutes"], -0.5)

    def test_all_unknown_truth_does_not_imply_perfect_duration_agreement(self):
        result = summarize(align(truth("A", ["unclassified"]), prediction("A", ["wake"])))
        self.assertIsNone(result["coverage_on_known_truth"])
        self.assertIsNone(result["abstention_inclusive"]["macro_f1_fixed4"])
        self.assertIsNone(result["nights"][0]["durations"]["wake"]["bias_minutes"])

    def test_perfect_four_class_predictions_and_unknown_truth(self):
        stages = ["wake", "light", "deep", "rem", "unclassified"]
        result = summarize(align(truth("A", stages), prediction("A", stages)))
        self.assertEqual(result["unknown_truth_epochs"], 1)
        self.assertEqual(result["abstention_inclusive"]["macro_f1_fixed4"], 1)
        self.assertEqual(result["abstention_inclusive"]["cohen_kappa"], 1)
        self.assertEqual(result["coverage_on_known_truth"], 1)

    def test_outer_folds_are_participant_disjoint_and_cover_each_test_subject_once(self):
        identifiers = [str(i) for i in range(31)]
        splits = folds(identifiers)
        self.assertEqual(splits, folds(list(reversed(identifiers))))
        self.assertEqual(sorted(s for f in splits for s in f["test_subjects"]), sorted(identifiers))
        for split in splits:
            self.assertFalse(set(split["train_subjects"]) & set(split["test_subjects"]))
            self.assertFalse(set(split["validation_subjects"]) & set(split["test_subjects"]))

    def test_source_defined_n4_and_unscored_labels_are_explicit(self):
        self.assertEqual(map_stage("4"), "deep")
        self.assertEqual(map_stage("-1"), "unclassified")
        for code in ("1.5", "nan", "inf", "6"):
            with self.assertRaises(ValueError):
                map_stage(code)

    def test_leakage_rejected_even_across_different_nights(self):
        manifest = {"train_subjects": ["A"], "validation_subjects": [], "test_subjects": ["A"],
                    "frozen_model_id": "example", "preprocessing_id": "none"}
        with self.assertRaisesRegex(ValueError, "leakage"):
            validate_split(manifest, {"A"})
        manifest["train_subjects"] = []
        with self.assertRaisesRegex(ValueError, "exactly"):
            validate_split(manifest, {"A", "B"})
        validate_split(manifest, {"A"})

    def test_outside_predictions_and_overlapping_epochs_rejected(self):
        with self.assertRaisesRegex(ValueError, "outside"):
            align(truth("A", ["wake"]), prediction("B", ["wake"]))
        with self.assertRaisesRegex(ValueError, "nonoverlapping"):
            align(truth("A", ["wake", "light"], [0, 15]), {})
        with self.assertRaisesRegex(ValueError, "nonoverlapping"):
            align(truth("A", ["wake", "light"], [0, 31]), {})

    def test_gap_cannot_make_sustained_onset_or_supply_its_duration(self):
        stages = ["wake"] + ["light"] * 10
        starts = [0] + list(range(30, 180, 30)) + list(range(210, 360, 30))
        rows = align(truth("A", stages, starts), prediction("A", stages, starts))
        night = night_metrics(rows)[0]
        self.assertIsNone(night["onset"]["sustained_5_minutes"]["truth"]["time_s"])
        self.assertEqual(night["durations"]["light"]["truth_minutes"], 5)
        self.assertEqual(night["onset"]["first_sleep"]["error_minutes"], 0)

    def test_missing_before_onset_is_censored_not_zero_error(self):
        rows = align(truth("A", ["wake", "light", "deep"]), prediction("A", ["unclassified", "light", "deep"]))
        onset = night_metrics(rows)[0]["onset"]["first_sleep"]
        self.assertEqual(onset["prediction"]["time_s"], 30)
        self.assertTrue(onset["prediction"]["censored_by_prior_missing"])
        self.assertIsNone(onset["error_minutes"])

    def test_recording_starting_asleep_is_left_censored(self):
        rows = align(truth("A", ["light", "deep"]), prediction("A", ["light", "deep"]))
        self.assertIsNone(night_metrics(rows)[0]["onset"]["first_sleep"]["error_minutes"])

    def test_unknown_motion_does_not_become_quiet_wake(self):
        result = summarize(align(truth("A", ["wake", "light"], quiet=None), prediction("A", ["light", "wake"])))
        self.assertEqual(result["quiet_awake"]["quiet_known_truth_epochs"], 0)
        self.assertIsNone(result["quiet_awake"]["false_negative_rate_classified"])
        result = summarize(align(truth("A", ["wake", "light"]), prediction("A", ["light", "wake"])))
        self.assertEqual(result["quiet_awake"]["false_negative_rate_classified"], 1)
        self.assertEqual(result["quiet_awake"]["false_positive_rate_classified"], 1)

    def test_participant_bootstrap_deterministic_and_not_epoch_weighted(self):
        a = align(truth("A", ["wake", "light", "deep", "rem"]), prediction("A", ["wake", "light", "deep", "rem"]))
        b = align(truth("B", ["wake", "light", "deep", "rem"] * 5), {})
        result = bootstrap_participants(a + b, repeats=200)
        self.assertEqual(result, bootstrap_participants(a + b, repeats=200))
        self.assertEqual(result["intervals"]["coverage"]["participant_mean"], 0.5)
        self.assertAlmostEqual(summarize(a + b)["coverage_on_known_truth"], 1 / 6)
        self.assertIsNone(bootstrap_participants(a)["intervals"])

    def test_csv_validation_and_full_file_evaluation(self):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory)
            truth_path, pred_path, split_path = (path / s for s in ("truth.csv", "predictions.csv", "split.json"))
            truth_path.write_text("subject_id,night_id,epoch_start_s,truth\nA,n,0,wake\nA,n,30,light\n")
            pred_path.write_text("subject_id,night_id,epoch_start_s,prediction\nA,n,0,wake\n")
            split_path.write_text(json.dumps({"train_subjects": [], "validation_subjects": [], "test_subjects": ["A"],
                                              "frozen_model_id": "test", "preprocessing_id": "test"}))
            result = evaluate(truth_path, pred_path, split_path)
            self.assertEqual(result["coverage_on_known_truth"], 0.5)
            self.assertEqual(len(result["provenance"]["files_sha256"]), 3)
            pred_path.write_text("subject_id,night_id,epoch_start_s,prediction\nA,n,nan,wake\n")
            with self.assertRaisesRegex(ValueError, "nonfinite"):
                read_csv(pred_path, "prediction")
            pred_path.write_text("subject_id,night_id,epoch_start_s,prediction\nA,n,0,wake\nA,n,0,light\n")
            with self.assertRaisesRegex(ValueError, "duplicate"):
                read_csv(pred_path, "prediction")


if __name__ == "__main__":
    unittest.main()
