import json
import unittest
from pathlib import Path

from whoop.accuracy.unified_reliability_diagnostics import summarize_ppg_reliability


class V17UnifiedReliabilityTests(unittest.TestCase):
    def test_python_swift_parity_vector(self):
        rows = [
            {"heart_rate": 60, "signal_quality_log_variance": -5.5, "cardiac_flags": 0x00},
            {"heart_rate": 62, "signal_quality_log_variance": -5.5, "cardiac_flags": 0x20},
            {"heart_rate": 65, "signal_quality_log_variance": -4.2, "cardiac_flags": 0x01, "byte24_raw": 0x80, "strap_fit_state_raw": 2},
            {"heart_rate": 70, "signal_quality_log_variance": -4.2, "cardiac_flags": 0x20, "strap_fit_state_raw": 3},
            {"heart_rate": 0, "signal_quality_log_variance": -2.0, "cardiac_flags": 0x20, "byte24_raw": 0x04, "skin_temp_c": 25.0},
            {"heart_rate": 60, "signal_quality_log_variance": None, "cardiac_flags": None},
        ]
        s = summarize_ppg_reliability(rows)
        self.assertEqual(s.assessed, 5)
        self.assertEqual(s.ultra_clean, 1)
        self.assertEqual(s.clean_expanded, 2)
        self.assertEqual(s.degraded_b5, 1)
        self.assertEqual(s.poor_sq, 1)
        self.assertEqual(s.ibi_irregular_bit0, 1)
        self.assertEqual(s.direct_ibi_fallback_b24_bit7, 1)
        self.assertEqual(s.strap_fit_nonzero, 2)
        self.assertEqual(s.strap_fit_state_2, 1)
        self.assertEqual(s.hr_zero_total, 1)
        self.assertEqual(s.hr_zero_poor_sq, 1)
        self.assertEqual(s.hr_zero_b5, 1)
        self.assertEqual(s.has_aux12_hr_zero, 1)
        self.assertEqual(s.hr_zero_warmup_b24_bit2, 1)
        self.assertEqual(s.hr_zero_cold_skin, 1)

    def test_v17_fixture_invariants(self):
        path = Path(__file__).resolve().parents[1] / "tools" / "research" / "v17_unified_reliability_fixtures.json"
        data = json.loads(path.read_text(encoding="utf-8"))
        self.assertFalse(data["binary_equivalence_assumed"])
        self.assertFalse(data["type40_is_clinical_reference"])

        p2 = data["phase2_unified_reliability"]
        self.assertEqual(p2["n_train"] + p2["n_holdout"], p2["n_total"])
        ci = p2["bootstrap_ci95_delta_auc"]
        # sq + b5 beats sq_only with 95% CI strictly > 0.
        self.assertTrue(ci["sq+b5 - sq_only"]["excludes_zero"])
        self.assertGreater(ci["sq+b5 - sq_only"]["ci95_low"], 0.01)
        # Adding correlated flags linearly hurts AUC with 95% CI strictly < 0.
        self.assertTrue(ci["sq+mot+b5+b6 - sq+b5"]["excludes_zero"])
        self.assertLess(ci["sq+mot+b5+b6 - sq+b5"]["ci95_high"], 0.0)
        self.assertTrue(ci["sq+mot+all_cf - sq+b5"]["excludes_zero"])
        self.assertLess(ci["sq+mot+all_cf - sq+b5"]["ci95_high"], 0.0)

        # sq+b5 beats sq_only in ALL THREE motion bands.
        for band in ("still_le002", "light_002_010", "active_gt010"):
            m = p2["motion_stratified_auc"][band]
            self.assertGreater(m["sq+b5"], m["sq_only"] + 0.015)

        # Phase 3 dropout & stress invariants.
        p3 = data["phase3_population"]
        self.assertEqual(p3["hr0_flags"]["sq_gt_-3.5"], p3["hr0_total"])
        self.assertGreater(p3["hr0_flags"]["b24_b2_warmup"] / p3["hr0_flags"]["has_aux12"], 0.95)
        self.assertEqual(sum(p3["sleep_tiers"].values()) + sum(p3["awake_tiers"].values()), p3["total_r18_rows"])

        st = data["phase3_stress_quality"]["by_category"]
        self.assertGreater(st["hr_only_rr>=20"]["b5_pct"], 75.0)
        self.assertGreater(st["hr_only_rr>=20"]["b6_pct"], 55.0)
        self.assertLess(st["hr_only_rr>=20"]["sq_le_minus5_2_pct"], 10.0)
        self.assertGreater(st["hrv_measured"]["sq_le_minus5_2_pct"], 70.0)


if __name__ == "__main__":
    unittest.main()
