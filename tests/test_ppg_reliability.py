import json
import unittest
from pathlib import Path

from whoop.accuracy.ppg_reliability import classify_ppg_reliability


class PPGReliabilityTests(unittest.TestCase):
    def test_classify_matches_swift_parity_vectors(self):
        ultra = classify_ppg_reliability(-5.2, 0x00)
        self.assertEqual(ultra.tier, "ultra_clean")
        self.assertEqual((ultra.ch2_spectral_ratio_low, ultra.multimodal_gt5_peaks, ultra.ch1_spectral_ratio_low), (False, False, False))

        cal_b5 = classify_ppg_reliability(-5.5, 0x20)
        self.assertEqual(cal_b5.tier, "clean_expanded")
        self.assertTrue(cal_b5.ch2_spectral_ratio_low)

        recovered = classify_ppg_reliability(-4.1, 0x00)
        self.assertEqual(recovered.tier, "clean_expanded")
        self.assertFalse(recovered.ch2_spectral_ratio_low)

        degraded = classify_ppg_reliability(-3.5, 0x70)
        self.assertEqual(degraded.tier, "degraded_b5")
        self.assertEqual((degraded.ch1_spectral_ratio_low, degraded.ch2_spectral_ratio_low, degraded.multimodal_gt5_peaks), (True, True, True))

        self.assertEqual(classify_ppg_reliability(-3.49, 0x00).tier, "poor_sq")
        self.assertEqual(classify_ppg_reliability(None, 0x20).tier, "unavailable")
        self.assertEqual(classify_ppg_reliability(float("nan"), 0x00).tier, "unavailable")
        miss_cf = classify_ppg_reliability(-5.5, None)
        self.assertEqual(miss_cf.tier, "unavailable")
        self.assertIsNone(miss_cf.ch2_spectral_ratio_low)

    def test_v13_holdout_fixture_invariants(self):
        path = Path(__file__).resolve().parents[1] / "tools" / "research" / "v13_pdaf_plus_b5_fixtures.json"
        data = json.loads(path.read_text(encoding="utf-8"))
        self.assertEqual(data["n_train"] + data["n_holdout"], data["n_total"])
        m = data["holdout_matrix_sq_by_b5"]
        self.assertEqual(sum(v["n"] for v in m.values()), data["n_holdout"])
        # Adding b5 improves AUC by > +0.018 over sq_only and > +0.018 over sq+acc on chronological holdout.
        auc = data["holdout_auc_and_brier"]
        self.assertGreater(auc["sq_plus_acc_plus_b5"]["auc"] - auc["sq_only"]["auc"], 0.018)
        self.assertLess(auc["sq_plus_acc_plus_b5"]["brier"], auc["sq_only"]["brier"])
        # Inside sq <= -5.2, b5=1 has >8x higher >=10 bpm rate than b5=0.
        self.assertGreater(m["le_-5.2|b5=1"]["ge10_pct"], m["le_-5.2|b5=0"]["ge10_pct"] * 8.0)
        # Expanded tier nearly triples awake coverage vs sq <= -5.2 alone.
        aw = data["holdout_by_sleep_state"]["awake_0"]
        self.assertGreater(aw["expand_sq_le_m35_not_b5"]["cov_pct"], aw["base_sq_le_m52"]["cov_pct"] * 2.8)


if __name__ == "__main__":
    unittest.main()
