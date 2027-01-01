import json
import unittest
from pathlib import Path


class V26MasterCoverageFixtureTests(unittest.TestCase):
    def test_v26_master_coverage_invariants(self):
        path = Path(__file__).resolve().parents[1] / "tools" / "research" / "v26_fw_coverage_fixtures.json"
        data = json.loads(path.read_text(encoding="utf-8"))
        self.assertFalse(data["proprietary_weights_committed"])
        self.assertFalse(data["binary_equivalence_with_50_44_assumed"])

        sm = data["subsystem_matrix"]
        tot = sum(v["total"] for v in sm.values())
        doc = sum(v.get("DOCUMENTED", 0) for v in sm.values())
        self.assertEqual(tot, data["total_functions_denominator"])
        self.assertEqual(doc, data["documented_functions_matched"])
        self.assertEqual(tot, 2748)
        self.assertEqual(doc, 311)

        # Core SIGPROC explicitly tracks 141 documented / 183 unexplored (43.5%).
        sp = sm["SIGPROC_UNLABELED"]
        self.assertEqual(sp["DOCUMENTED"] + sp["UNEXPLORED"], sp["total"])
        self.assertEqual(sp["total"], 324)

        # Clean-room FP16 param sums (zero weights committed).
        nd = data["new_v26_discoveries_clean_room"]
        self.assertEqual(nd["model_a_hr_nn"]["fp16_params_total"], 15810 + 93 + 2976 + 32 + 4 * 5096 + 6 * 52 + 2184 + 42 + 882 + 21 + 21)
        self.assertEqual(nd["model_b_secondary_nn"]["fp16_params_total"], 35 + 7 + 56 + 24 + 24 + 8 + 128 + 48)
        self.assertEqual(sum(nd["model_a_hr_nn"]["gatherer_r0_buckets"].values()), 136)
        self.assertEqual(nd["model_a_hr_nn"]["gatherer_r0_buckets"]["300..396"], 0)
        self.assertEqual(len(nd["rolling_context_windows_s"]), 7)
        self.assertEqual(len(nd["runtime_feature_flags"]), 8)


if __name__ == "__main__":
    unittest.main()
