import json
import unittest
from pathlib import Path


class V31Inner32AblationFixtureTests(unittest.TestCase):
    def test_v31_invariants(self):
        path = Path(__file__).resolve().parents[1] / "tools" / "research" / "v31_inner32_ablation_fixtures.json"
        data = json.loads(path.read_text(encoding="utf-8"))

        self.assertFalse(data["binary_equivalence_assumed"])
        self.assertFalse(data["personal_data_exported"])
        self.assertEqual(data["n_train"] + data["n_holdout"], data["n_total"])
        self.assertEqual(sum(v["n"] for v in data["motion_strata"].values()), data["n_holdout"])
        self.assertEqual(sum(v["n"] for v in data["xtab_sq_inner32"].values()), data["n_holdout"])

        # Both day-clustered 95% CIs span zero -> decision must stay KEEP_SQ_PLUS_B5_CI_SPANS_ZERO.
        lo1, hi1 = data["ci_95_sq_b5_q32_minus_sq_b5"]
        lo2, hi2 = data["ci_95_sq_b5_gate_minus_sq_b5"]
        self.assertLess(lo1, 0.0)
        self.assertGreater(hi1, 0.0)
        self.assertLess(lo2, 0.0)
        self.assertGreater(hi2, 0.0)
        self.assertEqual(data["decision"], "KEEP_SQ_PLUS_B5_CI_SPANS_ZERO")

        # Overparameterized full model hurts holdout vs sq+b5.
        self.assertLess(data["aucs"]["sq_b5_q32_mot_b6_b0"], data["aucs"]["sq_plus_b5"])


if __name__ == "__main__":
    unittest.main()
