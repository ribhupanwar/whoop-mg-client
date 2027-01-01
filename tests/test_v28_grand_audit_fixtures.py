import json
import unittest
from pathlib import Path


class V28GrandAuditFixtureTests(unittest.TestCase):
    def test_v28_invariants(self):
        path = Path(__file__).resolve().parents[1] / "tools" / "research" / "v28_grand_audit_fixtures.json"
        data = json.loads(path.read_text(encoding="utf-8"))
        self.assertFalse(data["binary_equivalence_assumed"])
        self.assertFalse(data["proprietary_weights_committed"])

        p0 = data["p0_reconciliation"]
        self.assertEqual(p0["v26_validated_bl_sigproc"] + len(p0["dropped_by_v26_filter"]), p0["v27_raw_bl_sigproc"])
        self.assertEqual(p0["v27_raw_bl_sigproc"] + p0["v26_prolog_only_sigproc"], p0["canonical_union_sigproc"])
        self.assertEqual(p0["canonical_real_sigproc_functions"], 345)
        self.assertEqual(p0["sigproc_seeds"] + p0["outside_transitive_count"] + p0["unreachable_from_sigproc_count"], p0["total_all_fns"])

        ast = data["p3_agc_live_validation"]["archive_stats"]
        self.assertEqual(
            ast["steady"]["n"] + ast["offset_only_chg"]["n"] + ast["led_chg"]["n"],
            ast["nonrep=0"]["n"] + ast["nonrep=1"]["n"] + ast["nonrep=2"]["n"] + ast["nonrep=3"]["n"],
        )
        # Live AGC LED & offset transitions increase >=5 bpm/s HR jumps by >12x vs steady state.
        self.assertGreater(ast["led_chg"]["hr_jump_ge5_pct"], ast["steady"]["hr_jump_ge5_pct"] * 12.0)
        self.assertGreater(ast["offset_only_chg"]["hr_jump_ge5_pct"], ast["steady"]["hr_jump_ge5_pct"] * 13.0)
        # All 3 channels reporting (nonrep=0) vs all 3 non-reporting (nonrep=3).
        self.assertEqual(ast["nonrep=0"]["hr_jump_ge5_pct"], 0.0)
        self.assertGreater(ast["nonrep=0"]["rr_cov_pct"], 90.0)
        self.assertEqual(ast["nonrep=3"]["sq_le_minus5_2_pct"], 0.0)


if __name__ == "__main__":
    unittest.main()
