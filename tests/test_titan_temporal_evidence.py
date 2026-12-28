"""Source-executed shadow evidence tests, without model dependencies."""
import math
import unittest

from tools.activity_episode_metrics import score_episode_streams
from tools.benchmark_activity_mhealth_stream import WIDTH, fixed_stream
from tools.titan_temporal_evidence import fixed_clock_evaluation
from whoop.titan_activity_intelligence import count_reps_physics_v2
from whoop.titan_neural_shadow import classification_summary
from whoop.titan_shadow_v2 import evaluate_gym_set_candidate_shadow


def row(mark=0, label=0, *, damaged=False):
    fields = ["0"] * 24
    fields[14] = str(mark * 9.80665)
    fields[16] = "9.80665"
    fields[23] = str(label)
    return " ".join(fields[:-1] if damaged else fields)


def block(mark, label):
    return [row(mark, label)] * WIDTH


def probs(axes):
    return [1.0, 0.0] if axes[0][0] < 0.5 else [0.3, 0.7]


class TitanTemporalEvidenceTests(unittest.TestCase):
    def test_summary_counts_unknown_false_accepts_and_rejects_missing_labels(self):
        summary = classification_summary(["walking"] + ["unknown_jump"] * 100,
                                         ["walking"] * 101, ["walking"])
        self.assertEqual(summary["known_accepted_accuracy"], 1.0)
        self.assertEqual(summary["accepted_precision_including_unknown"], 0.0099)
        self.assertEqual(summary["accepted_total"], 101)
        self.assertEqual(summary["unknown_false_accepted"], 100)
        self.assertEqual(summary["confusion"]["unknown_jump"]["walking"], 100)
        self.assertIsNone(classification_summary(["walking"], ["abstain"], ["walking"])
                          ["accepted_precision_including_unknown"])
        for truth, pred, labels in [
                (["walking", "rest"], ["walking"], ["walking", "rest"]),
                (["walking"], ["typo"], ["walking"]),
                (["unsupported"], ["walking"], ["walking"]),
                (["walking"], ["walking"], ["walking", "walking"]),
                (["walking"], ["walking"], ["walking", "abstain"])]:
            with self.subTest(truth=truth, pred=pred, labels=labels):
                with self.assertRaises(ValueError):
                    classification_summary(truth, pred, labels)

    def test_actual_clock_context_gap_and_subject_reset(self):
        invalid = block(0, 4)
        invalid[0] = row(0, 4, damaged=True)
        # A whole unlabelled window remains genuine context, not deleted time.
        test = block(0, 4) + block(0, 0) + block(1, 1) + invalid + block(1, 1)
        calls = []
        def tracked(axes):
            calls.append(axes[0][0])
            return probs(axes)
        report = fixed_clock_evaluation([(8, test), (9, block(1, 1))],
                                        ("walking", "rest"), {"baseline": lambda _: "rest"},
                                        probability_predictor=tracked, threshold=.5)
        self.assertEqual(len(calls), 5)
        self.assertEqual(report["by_subject"]["8"]["counts"], {
            "full_windows": 5, "annotated_windows": 3, "unscored_windows": 2,
            "invalid_sensor_windows": 1, "annotated_invalid_sensor_windows": 0,
            "unknown_annotated_windows": 0, "invalid_cnn_output_windows": 0,
            "partial_tail_samples": 0,
        })
        # The invalid row also lacks a valid annotation -> unscored. After
        # missing sensor evidence, and at next subject, prior walking cannot bleed.
        scores = report["models"]["cnn_ema"]["classification"]["confusion"]
        self.assertEqual(scores["rest"], {"walking": 1, "rest": 2, "abstain": 0})
        self.assertEqual(scores["walking"]["walking"], 1)
        self.assertEqual(report["by_subject"]["8"]["classification"]["cnn_ema"]["unscored_accepted_windows"], 1)
        # Old compressed label-aligned replay removed all unlabelled/invalid
        # intervals and had no way to identify this reset.
        windows, _ = fixed_stream(test, lambda a: a)
        self.assertEqual([a for a, _, _ in windows], list(range(0, 5 * WIDTH, WIDTH)))
        self.assertIsNone(windows[3][2])

    def test_label_independence_and_mixed_unknown_windows(self):
        lines = block(0, 4) + [row(1, 4)] * 250 + [row(1, 1)] * 250 + block(1, 12)
        alt = [" ".join(r.split()[:23] + ["0"]) for r in lines]
        seen = []
        for source in (lines, alt):
            calls = []
            def predictor(axes):
                calls.append(axes[0][0])
                return "walking"
            rep = fixed_clock_evaluation([(8, source)], ("walking", "rest"), {"base": predictor})
            seen.append(calls)
        self.assertEqual(seen[0], seen[1])
        self.assertEqual(len(seen[0]), 3)
        rep = fixed_clock_evaluation([(8, lines)], ("walking", "rest"), {"base": lambda _: "walking"})
        s = rep["models"]["base"]["classification"]
        self.assertEqual(s["known_total"], 1)
        self.assertEqual(s["unknown_false_accepted"], 1)
        self.assertEqual(s["accepted_precision_including_unknown"], .5)
        # Named classes absent from the supplied known label set are explicit
        # open-set negatives, not silently omitted annotations.
        rep = fixed_clock_evaluation([(8, block(1, 9))], ("walking",), {"base": lambda _: "walking"})
        self.assertEqual(rep["models"]["base"]["classification"]["unknown_false_accepted"], 1)

    def test_annotated_missing_sensor_and_invalid_cnn_output(self):
        bad_sensor = block(0, 4)
        bad_sensor[0] = bad_sensor[0].replace("9.80665", "NaN")
        calls = iter(([1., 0.], [float("nan"), 0.], [.3, .7]))
        rep = fixed_clock_evaluation(
            [(8, block(0, 4) + bad_sensor + block(1, 1) + block(1, 1))],
            ("walking", "rest"), {"base": lambda _: "rest"},
            probability_predictor=lambda _: next(calls), threshold=.5)
        c = rep["by_subject"]["8"]["counts"]
        self.assertEqual(c["annotated_invalid_sensor_windows"], 1)
        self.assertEqual(c["invalid_cnn_output_windows"], 1)
        self.assertEqual(rep["models"]["cnn_ema"]["classification"]["confusion"]["rest"],
                         {"walking": 0, "rest": 1, "abstain": 1})
        self.assertEqual(rep["models"]["base"]["classification"]["confusion"]["rest"]["rest"], 2)
        self.assertEqual(rep["models"]["cnn"]["classification"]["confusion"]["walking"]["abstain"], 1)

    def test_generic_episode_scoring_censors_mixed_and_invalid(self):
        score = score_episode_streams(
            [[(False, "walking", "walking"), (True, None, "walking"),
              (True, "walking", "walking")]], labels=("walking",), window_seconds=10)
        self.assertEqual(score["walking"]["merged_predicted_runs"], 1)
        self.assertEqual(score["walking"]["start_error"]["count"], 0)
        self.assertEqual(score["walking"]["end_error"]["count"], 0)
        self.assertEqual(score["walking"]["unscored_predicted_windows"], 1)
        with self.assertRaises(ValueError):
            score_episode_streams([[]], labels=("unknown",))
        with self.assertRaises(ValueError):
            fixed_clock_evaluation([(8, []), (8, [])], ("walking",), {"base": lambda _: "walking"})

    def test_known_short_rejected_window_retains_duration(self):
        diag = {"is_periodic_set": True, "acf": .8, "ibi_cv": .1}
        for n, hz, expected in ((0, 50, 0.), (1, 50, .02), (5, 50, .1), (9, 50, .18), (9, 10, .9)):
            with self.subTest(n=n, hz=hz):
                result = evaluate_gym_set_candidate_shadow(
                    [0.] * n, [0.] * n, [1.] * n, hz=hz, rep_count=5, diagnostics=diag)
                self.assertFalse(result.accepted)
                self.assertEqual(result.reason, "insufficient_samples")
                self.assertEqual(result.duration_s, expected)
        for axes in (
            ([0.], [], [1.]),
            ([float("nan")], [0.], [1.]),
            ([0.], [0.], [float("inf")]),
        ):
            result = evaluate_gym_set_candidate_shadow(
                *axes, hz=50, rep_count=5, diagnostics=diag)
            self.assertFalse(result.accepted)
            self.assertEqual(result.reason, "invalid_sensor_evidence")
        bad_rate = evaluate_gym_set_candidate_shadow(
            [0.], [0.], [1.], hz=float("nan"), rep_count=5, diagnostics=diag)
        self.assertFalse(bad_rate.accepted)

    def test_actual_stage_e_periodic_control_and_malformed_evidence(self):
        n = 600
        x = [.6 * math.sin(2 * math.pi * .5 * i / 50) for i in range(n)]
        y, z = [0.] * n, [1.] * n
        reps, diagnostics = count_reps_physics_v2(x, y, z, hz=50)
        self.assertEqual(reps, 5)
        self.assertTrue(diagnostics["is_periodic_set"])
        def decision(a=x, b=y, c=z, hz=50, reps=reps, diag=diagnostics):
            return evaluate_gym_set_candidate_shadow(a,b,c,hz=hz,rep_count=reps,diagnostics=diag)
        good = decision()
        self.assertTrue(good.accepted)
        self.assertEqual(good.peak_acf, diagnostics["acf"])
        self.assertEqual(good.period_cv, diagnostics["ibi_cv"])
        for name, kwargs in [
            ("partial_axes", {"b": y[:-1]}), ("nan_sensor", {"a": x[:-1] + [float("nan")]}),
            ("inf_sensor", {"c": z[:-1] + [float("inf")]}),
            ("huge_overflow", {"a": [1e308, -1e308] * 300}),
            ("nan_hz", {"hz": float("nan")}), ("inf_hz", {"hz": float("inf")}),
            ("zero_hz", {"hz": 0}), ("fractional_reps", {"reps": 5.5}),
            ("missing_acf", {"diag": {"is_periodic_set": True, "ibi_cv": .1}}),
            ("missing_cv", {"diag": {"is_periodic_set": True, "acf": .8}}),
            ("nan_acf", {"diag": {**diagnostics, "acf": float("nan")}}),
            ("nan_cv", {"diag": {**diagnostics, "ibi_cv": float("nan")}}),
            ("negative_cv", {"diag": {**diagnostics, "ibi_cv": -.1}}),
            ("invalid_acf", {"diag": {**diagnostics, "acf": 1.1}}),
            ("truthy_periodic", {"diag": {**diagnostics, "is_periodic_set": "yes"}}),
            ("missing_diagnostics", {"diag": None}),
            ("weak_acf", {"diag": {**diagnostics, "acf": .44}}),
            ("irregular_cv", {"diag": {**diagnostics, "ibi_cv": .36}}),
        ]:
            with self.subTest(name=name):
                self.assertFalse(decision(**kwargs).accepted)
        self.assertTrue(decision(diag={"is_periodic_set": True, "acf_peak": .8, "period_cv": .1}).accepted)


if __name__ == "__main__":
    unittest.main()
