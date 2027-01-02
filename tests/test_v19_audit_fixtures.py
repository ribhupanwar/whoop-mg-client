import json
import unittest
from pathlib import Path


class V19AuditFixtureTests(unittest.TestCase):
    def test_v19_invariants(self):
        path = Path(__file__).resolve().parents[1] / "tools" / "research" / "v19_rr_filter_fit_burst_fixtures.json"
        data = json.loads(path.read_text(encoding="utf-8"))
        self.assertFalse(data["binary_equivalence_assumed"])
        self.assertFalse(data["ecg_ground_truth_available"])
        self.assertEqual(data["total_r18_fit_rows"], 2503129)

        # 20% delta RR filter rejects 33.15% of b0=1 beats vs 0.34% of b0=0,
        # yet 66.85% of b0=1 pass with 1.57x higher post-filter RMSSD.
        f0 = data["rr_20pct_filter_by_b0"]["b0=0"]
        f1 = data["rr_20pct_filter_by_b0"]["b0=1"]
        self.assertGreater(f0["accept_pct"], 99.0)
        self.assertGreater(f1["reject_pct"], 30.0)
        self.assertGreater(f1["accept_pct"], 65.0)
        self.assertGreater(f1["post_filter_rmssd_ms"], f0["post_filter_rmssd_ms"] * 1.5)

        # Nonzero STRAP_FIT_DETECTOR (1, 2, 3) collapses optical quality across ALL motion bands.
        fm = data["fit_by_motion"]
        for mb in ("still", "light", "active"):
            for fit in (1, 2, 3):
                row = fm[f"{mb}|fit={fit}"]
                self.assertLess(row["sq_le_minus5_2_pct"], 1.0)
                self.assertGreater(row["b5_pct"], 85.0)
                if mb == "active":
                    self.assertLessEqual(row["rr_cov_pct"], 0.05)

        # Negative result: spectral burst stream is active >98% of aux12 seconds (uninformative presence flag).
        self.assertGreater(data["n_burst_seconds"], 900000)


if __name__ == "__main__":
    unittest.main()
