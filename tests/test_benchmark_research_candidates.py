import math

import unittest

from whoop.accuracy.benchmark import (
    AlignedPair,
    align_by_timestamp,
    benchmark_candidate,
    benchmark_series,
    chronological_holdout,
)
from whoop.accuracy.comparison import (
    compare_day_strain,
    compare_recovery,
    compare_sleep_performance,
)
from whoop.health import Baseline


class AlignTests(unittest.TestCase):
    def test_aligns_on_shared_timestamps_only(self):
        ref = [(1, 10.0), (2, 20.0), (3, 30.0)]
        cand = [(2, 21.0), (3, 28.0), (4, 40.0)]
        aligned, diag = align_by_timestamp(ref, cand)
        self.assertEqual([p.timestamp for p in aligned], [2, 3])
        self.assertEqual(diag.total_reference_rows, 3)
        self.assertEqual(diag.missing_candidate_value, 1)  # ts=1 has no candidate
        self.assertEqual(diag.aligned_rows, 2)

    def test_missing_reference_value_counted(self):
        ref = [(1, None), (2, 20.0)]
        cand = [(1, 10.0), (2, 21.0)]
        aligned, diag = align_by_timestamp(ref, cand)
        self.assertEqual(len(aligned), 1)
        self.assertEqual(diag.missing_reference_value, 1)

    def test_non_finite_dropped_not_zeroed(self):
        ref = [(1, float("nan")), (2, 20.0)]
        cand = [(1, 10.0), (2, 21.0)]
        aligned, diag = align_by_timestamp(ref, cand)
        self.assertEqual(len(aligned), 1)
        self.assertEqual(diag.non_finite_values, 1)


class HoldoutTests(unittest.TestCase):
    def test_chronological_split_is_prefix_suffix(self):
        pairs = [AlignedPair(i, float(i), float(i)) for i in range(10)]
        split = chronological_holdout(pairs, train_fraction=0.7)
        self.assertIsNotNone(split)
        self.assertEqual(len(split.train), 7)
        self.assertEqual(len(split.test), 3)
        self.assertEqual(split.train[-1].timestamp, 6)
        self.assertEqual(split.test[0].timestamp, 7)

    def test_too_few_pairs_returns_none(self):
        pairs = [AlignedPair(i, float(i), float(i)) for i in range(3)]
        self.assertIsNone(chronological_holdout(pairs))

    def test_generalization_gap_zero_on_perfect_fit(self):
        pairs = [AlignedPair(i, float(i), float(i)) for i in range(10)]
        split = chronological_holdout(pairs)
        self.assertAlmostEqual(split.generalization_gap, 0.0, places=6)


class BenchmarkTests(unittest.TestCase):
    def test_perfect_candidate_has_zero_mae_and_unit_correlation(self):
        ref = [(i, float(i)) for i in range(1, 11)]
        cand = [(i, float(i)) for i in range(1, 11)]
        report = benchmark_candidate("recovery", ref, cand)
        self.assertEqual(report.aligned_rows, 10)
        self.assertAlmostEqual(report.stats.mae, 0.0, places=6)
        self.assertAlmostEqual(report.pearson_r, 1.0, places=6)
        self.assertTrue(report.accuracy_established)
        self.assertEqual(report.coverage_pct, 100.0)

    def test_constant_series_correlation_is_none_not_zero(self):
        ref = [(i, 5.0) for i in range(1, 6)]
        cand = [(i, float(i)) for i in range(1, 6)]
        report = benchmark_candidate("day_strain", ref, cand)
        self.assertIsNone(report.pearson_r)

    def test_no_reference_is_not_established(self):
        report = benchmark_candidate("recovery", [], [])
        self.assertFalse(report.accuracy_established)
        self.assertIn("cannot be established", report.note)
        self.assertIsNone(report.stats)

    def test_coverage_reflects_missing_candidate(self):
        ref = [(i, float(i)) for i in range(1, 11)]
        cand = [(i, float(i)) for i in range(1, 6)]  # only half present
        report = benchmark_candidate("recovery", ref, cand)
        self.assertEqual(report.aligned_rows, 5)
        self.assertEqual(report.coverage_pct, 50.0)

    def test_held_out_split_present_with_enough_rows(self):
        ref = [(i, float(i)) for i in range(1, 21)]
        cand = [(i, float(i) + 1.0) for i in range(1, 21)]
        report = benchmark_candidate("recovery", ref, cand)
        self.assertIsNotNone(report.held_out)
        self.assertAlmostEqual(report.stats.mae, 1.0, places=6)

    def test_benchmark_series_scores_each_candidate(self):
        ref = [(i, float(i)) for i in range(1, 11)]
        reports = benchmark_series(
            "recovery",
            ref,
            {
                "perfect": [(i, float(i)) for i in range(1, 11)],
                "offset": [(i, float(i) + 2.0) for i in range(1, 11)],
            },
        )
        self.assertAlmostEqual(reports["perfect"].stats.mae, 0.0, places=6)
        self.assertAlmostEqual(reports["offset"].stats.mae, 2.0, places=6)


class ComparisonTests(unittest.TestCase):
    def setUp(self):
        self.baseline = Baseline(
            ln_rmssd_mean=4.2, ln_rmssd_sd=0.15, rhr_mean=58.0, rhr_sd=3.0, days=14
        )

    def test_recovery_divergence_row(self):
        row = compare_recovery(4.0, 60.0, 7.5, 8.0, self.baseline)
        self.assertEqual(row.metric, "recovery")
        self.assertIsNotNone(row.production_value)
        self.assertIsNotNone(row.candidate_value)

    def test_sleep_performance_divergence_row(self):
        row = compare_sleep_performance(7.5, 8.0, 92.0, 2)
        self.assertEqual(row.metric, "sleep_performance")
        self.assertIsNotNone(row.production_value)

    def test_day_strain_divergence_row(self):
        row = compare_day_strain(120.0, 60.0)
        self.assertEqual(row.metric, "day_strain")
        self.assertIsNotNone(row.production_value)
        self.assertIsNotNone(row.candidate_value)
        self.assertIsNotNone(row.abs_difference)


if __name__ == "__main__":
    unittest.main()