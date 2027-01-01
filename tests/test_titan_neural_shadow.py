"""Dependency-free unit tests for the TITAN lightweight 1D CNN shadow research module."""

from __future__ import annotations

import math
import unittest

from whoop.titan_neural_shadow import (
    WindowContext,
    aggregate_temporal_probabilities,
    apply_user_correction_overlay,
    boundary_error_stats,
    build_orientation_aware_tensor,
    classification_summary,
    estimate_cnn_macs,
    fit_open_set_threshold,
    fit_temperature_scaling,
    softmax_row,
    top_k_predictions,
)


class TestTitanNeuralShadow(unittest.TestCase):
    def test_orientation_aware_tensor_shape_and_invariance(self) -> None:
        t = 100
        axes = [
            [0.0] * t,
            [0.0] * t,
            [1.0 + 0.2 * math.sin(2 * math.pi * i / 10.0) for i in range(t)],
            [15.0 * math.cos(2 * math.pi * i / 10.0) for i in range(t)],
            [0.0] * t,
            [0.0] * t,
        ]
        x = build_orientation_aware_tensor(axes)
        self.assertEqual(len(x), 9)
        self.assertEqual(len(x[0]), t)
        for ch in x:
            self.assertTrue(all(math.isfinite(v) for v in ch))

        # Rotating gravity/motion by 90 degrees around Y preserves orientation-invariant channels 3..5
        axes_rot = [axes[2], axes[1], [-v for v in axes[0]], axes[3], axes[4], axes[5]]
        xr = build_orientation_aware_tensor(axes_rot)
        for c in (3, 4, 5):
            for a, b in zip(x[c], xr[c]):
                self.assertAlmostEqual(a, b, places=6)

        with self.assertRaises(ValueError):
            build_orientation_aware_tensor([[0.0] * 10] * 5)
        bad = [list(r) for r in axes]
        bad[0][0] = float("nan")
        with self.assertRaises(ValueError):
            build_orientation_aware_tensor(bad)

    def test_context_masking_never_fabricates_absent_modalities(self) -> None:
        ctx = WindowContext(hr_norm=0.9, has_hr=0.0, cadence_norm=0.7, has_cadence=0.0)
        arr = ctx.as_list()
        self.assertEqual(len(arr), 8)
        self.assertEqual(arr[:4], [0.0, 0.0, 0.0, 0.0])

    def test_temperature_scaling_threshold_topk_and_temporal_ema(self) -> None:
        logits = [[4.0, 0.2, 0.1], [0.1, 4.0, 0.2], [0.1, 0.2, 4.0]]
        targets = [0, 1, 2]
        t = fit_temperature_scaling(logits, targets)
        self.assertGreater(t, 0.0)
        probs = [softmax_row(row, t) for row in logits]
        for row in probs:
            self.assertAlmostEqual(sum(row), 1.0, places=6)
        thresh = fit_open_set_threshold(probs, targets, target_accept_rate=0.90)
        self.assertGreater(thresh, 0.5)

        top3 = top_k_predictions(probs[0], ["walk", "run", "cycle", "row"], k=3)
        self.assertEqual(top3[0][0], "walk")
        self.assertEqual(len(top3), 3)

        agg = aggregate_temporal_probabilities([[0.9, 0.1], [0.1, 0.9]], alpha=0.5)
        self.assertAlmostEqual(agg[1][0], 0.5, places=6)
        self.assertAlmostEqual(agg[1][1], 0.5, places=6)

    def test_user_correction_overlay_bounded_and_reversible(self) -> None:
        base = [0.4, 0.4, 0.2]
        labels = ["cycling", "elliptical", "rowing"]
        self.assertEqual(apply_user_correction_overlay(base, labels, None, boost=0.2), base)
        boosted = apply_user_correction_overlay(base, labels, "elliptical", boost=0.9)
        self.assertGreater(boosted[1], base[1])
        self.assertAlmostEqual(sum(boosted), 1.0, places=6)

    def test_complexity_boundary_and_summary_metrics(self) -> None:
        c = estimate_cnn_macs(seq_len=100, in_channels=9, num_classes=8)
        self.assertLess(c["params"], 25_000)
        self.assertLess(c["int8_weight_bytes_est"], 25_000)
        self.assertLess(c["macs_per_window"], 1_000_000)

        b = boundary_error_stats(["rest", "rest", "walk", "walk"], ["rest", "walk", "walk", "walk"], window_seconds=10.0)
        self.assertEqual(b["mean_boundary_error_s"], 10.0)

        s = classification_summary(
            ["walk", "run", "unknown_jump", "unknown_jump"],
            ["walk", "abstain", "abstain", "run"],
            ["walk", "run"],
        )
        self.assertEqual(s["coverage"], 0.5)
        self.assertEqual(s["accepted_accuracy"], 1.0)
        self.assertEqual(s["unknown_rejection_rate"], 0.5)
        self.assertEqual(s["unknown_false_accept_rate"], 0.5)


if __name__ == "__main__":
    unittest.main()
