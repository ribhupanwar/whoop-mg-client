import json
import unittest
from pathlib import Path


class V14RRStabilityFixtureTests(unittest.TestCase):
    def test_v14_full_archive_invariants(self):
        path = Path(__file__).resolve().parents[1] / "tools" / "research" / "v14_full_archive_rr_stability_fixtures.json"
        data = json.loads(path.read_text(encoding="utf-8"))
        self.assertFalse(data["binary_equivalence_assumed"])
        sq_bins = data["by_sq_b5_b6"]
        self.assertEqual(sum(v["n"] for v in sq_bins.values()), data["total_matched_rows"])

        # Inside sq <= -5.2, (!b5 & !b6) has >96% RR coverage and <=0.05% >250 ms RR jumps.
        clean = sq_bins["le_-5.2|b5=0|b6=0"]
        both = sq_bins["le_-5.2|b5=1|b6=1"]
        self.assertGreater(clean["rr_cov_pct"], 96.0)
        self.assertLessEqual(clean["rr_jump_gt250ms_pct"], 0.05)
        self.assertGreater(both["rr_jump_gt250ms_pct"], clean["rr_jump_gt250ms_pct"] * 15.0)

        # Across ALL motion bands, b5=1 increases >=5 bpm/s HR jumps by >12x (44.3x while still).
        mb = data["by_motion_b5"]
        self.assertEqual(sum(v["n"] for v in mb.values()), data["total_matched_rows"])
        self.assertGreater(mb["still_le002|b5=1"]["hr_jump_ge5_pct"], mb["still_le002|b5=0"]["hr_jump_ge5_pct"] * 40.0)
        self.assertGreater(mb["light_002_010|b5=1"]["hr_jump_ge5_pct"], mb["light_002_010|b5=0"]["hr_jump_ge5_pct"] * 12.0)
        self.assertGreater(mb["active_gt010|b5=1"]["hr_jump_ge5_pct"], mb["active_gt010|b5=0"]["hr_jump_ge5_pct"] * 18.0)


if __name__ == "__main__":
    unittest.main()
