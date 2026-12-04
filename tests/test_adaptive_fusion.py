"""Synthetic policy tests, not evidence of actual physiological accuracy."""
import unittest
from dataclasses import replace
from datetime import date, timedelta

from whoop.accuracy.adaptive_fusion import (
    Scope, Evidence, PairedNight, fuse, evaluate_calibration,
)


class AdaptiveFusionTests(unittest.TestCase):
    def setUp(self):
        self.scope = Scope("band-a", "50.43", "respiration", "breaths/min", "v6")
        self.rr = Evidence(self.scope, 100, 160, "rr_rsa", "RR", 15, .9,
                           True, True, True, True, "ecg-beats", "rr-1")
        self.ppg = replace(self.rr, family="ppg_modulation", source="PPG",
                           value=16, lineage="optical", evidence_id="ppg-1")

    def test_aligned_independent_agreement(self):
        result = fuse(self.scope, 100, 160, [self.rr, self.ppg])
        self.assertEqual(result.value, 15.5)
        self.assertEqual(result.accepted_sources, ("PPG", "RR"))

    def test_disagreement_never_averages(self):
        self.assertIsNone(fuse(self.scope, 100, 160, [self.rr, replace(self.ppg, value=19)]).value)

    def test_same_lineage_or_duplicate_does_not_vote(self):
        self.assertIsNone(fuse(self.scope, 100, 160, [self.rr, replace(self.ppg, lineage=self.rr.lineage)]).value)
        self.assertIsNone(fuse(self.scope, 100, 160, [self.rr, self.ppg, self.ppg]).value)

    def test_bad_provenance_window_and_quality(self):
        for change in ({"coverage": .79}, {"clock_verified": False}, {"identity_verified": False},
                       {"motion_passed": False}, {"quality_passed": False}, {"start": 101},
                       {"value": float("nan")}, {"evidence_id": ""},
                       {"scope": replace(self.scope, firmware="other")}):
            self.assertIsNone(fuse(self.scope, 100, 160, [self.rr, replace(self.ppg, **change)]).value)

    def nights(self):
        start = date(2026, 1, 1)
        return [PairedNight(self.scope, str(start + timedelta(days=i)), 15, 16, 15.8,
                            f"ref-{i}", "official_export") for i in range(30)]

    def test_heldout_bounded_calibration(self):
        report = evaluate_calibration(self.scope, self.nights(), "2026-01-16")
        self.assertAlmostEqual(report.offset, -.8)
        self.assertEqual(report.training_n, 15)
        self.assertEqual(report.common_holdout_n, 15)
        self.assertAlmostEqual(report.calibrated_mae, 0)
        self.assertEqual(report.gate, "holdout passed; independent review required")

    def test_future_reference_cannot_change_offset(self):
        rows = self.nights()
        altered = rows[:15] + [replace(r, reference=18) for r in rows[15:]]
        before = evaluate_calibration(self.scope, rows, "2026-01-16")
        after = evaluate_calibration(self.scope, altered, "2026-01-16")
        self.assertEqual(before.offset, after.offset)
        self.assertNotEqual(before.gate, after.gate)

    def test_no_promotion_on_missing_coverage(self):
        rows = self.nights()
        rows[-1] = replace(rows[-1], candidate=None)
        self.assertEqual(evaluate_calibration(self.scope, rows, "2026-01-16").gate,
                         "coverage regression")

    def test_reference_and_scope_guards(self):
        rows = self.nights()
        synthetic = [replace(r, reference_kind="synthetic") for r in rows]
        self.assertIsNone(evaluate_calibration(self.scope, synthetic, "2026-01-16").offset)
        with self.assertRaises(ValueError):
            evaluate_calibration(self.scope, rows + [rows[0]], "2026-01-16")
        with self.assertRaises(ValueError):
            evaluate_calibration(self.scope, [replace(rows[0], scope=replace(self.scope, firmware="other"))], "2026-01-16")

    def test_large_offset_rejected(self):
        rows = [replace(r, candidate=20) for r in self.nights()]
        self.assertIsNone(evaluate_calibration(self.scope, rows, "2026-01-16").offset)


if __name__ == "__main__":
    unittest.main()
