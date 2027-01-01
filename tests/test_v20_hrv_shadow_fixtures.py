import json
import unittest
from pathlib import Path


class V20HRVShadowFixtureTests(unittest.TestCase):
    def test_v20_hrv_shadow_invariants(self):
        path = Path(__file__).resolve().parents[1] / "tools" / "research" / "v20_p2_hrv_shadow_fixtures.json"
        data = json.loads(path.read_text(encoding="utf-8"))
        self.assertFalse(data["ecg_ground_truth_available"])
        self.assertEqual(data["n_valid_nights"], 38)

        c = data["shadow_candidates"]
        # C1_exclude_b0 moves median RMSSD by only -0.24 ms with 0/38 nights >2 ms and rho=0.9980.
        c1 = c["C1_exclude_b0"]
        self.assertEqual(c1["n_nights_abs_delta_gt2ms"], 0)
        self.assertGreater(c1["spearman_rho_vs_c0"], 0.995)
        self.assertGreater(c1["coverage_pct_of_c0"], 98.0)

        # C4_ultra_clean_b0_clear loses >20% coverage and shifts ALL 38 nights by >2 ms.
        c4 = c["C4_ultra_clean_b0_clear"]
        self.assertLess(c4["coverage_pct_of_c0"], 80.0)
        self.assertEqual(c4["n_nights_abs_delta_gt2ms"], 38)

        # b0=1 overlaps 2.14x higher HR deviation from 30-s sleep median (arousal/irregularity risk).
        ir = data["b0_irregularity_sensitivity"]
        self.assertGreater(ir["b0_hr_dev_from_30s_med_mean_bpm"], ir["ctrl_hr_dev_from_30s_med_mean_bpm"] * 2.0)


if __name__ == "__main__":
    unittest.main()
