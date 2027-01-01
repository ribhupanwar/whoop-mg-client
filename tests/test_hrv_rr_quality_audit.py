import json
import unittest
from pathlib import Path

from whoop.accuracy.hrv_rr_quality_audit import audit_resting_rr_provenance


class V18HRVQualityProvenanceTests(unittest.TestCase):
    def test_python_swift_parity_vector(self):
        samples = [
            {"unix": 100, "rr_intervals_ms": [900], "signal_quality_log_variance": -5.5, "cardiac_flags": 0x00},
            {"unix": 101, "rr_intervals_ms": [920], "signal_quality_log_variance": -5.5, "cardiac_flags": 0x00},
            {"unix": 102, "rr_intervals_ms": [1300], "signal_quality_log_variance": -4.2, "cardiac_flags": 0x01},
        ]
        res = audit_resting_rr_provenance(samples)
        self.assertEqual(res.total_pairs, 2)
        self.assertEqual(res.ultra_clean_b0_clear_pairs, 1)
        self.assertEqual(res.b0_flagged_pairs, 1)
        self.assertEqual(res.jump_gt250ms_pairs, 1)
        self.assertEqual(res.b0_jump_gt250ms_pairs, 1)
        self.assertAlmostEqual(res.b0_jump_share, 1.0)
        self.assertAlmostEqual(res.trimmed_le250_rmssd_ms, 20.0, places=3)
        self.assertGreater(res.raw_rmssd_ms, 250.0)

    def test_missing_cardiac_flags_never_counted_as_ultra_clean_b0_clear(self):
        samples = [
            {"unix": 100, "rr_intervals_ms": [900], "signal_quality_log_variance": -5.5, "cardiac_flags": None},
            {"unix": 101, "rr_intervals_ms": [915], "signal_quality_log_variance": -5.5, "cardiac_flags": None},
            {"unix": 102, "rr_intervals_ms": [925], "signal_quality_log_variance": -5.5, "cardiac_flags": 0x00},
        ]
        res = audit_resting_rr_provenance(samples)
        self.assertEqual(res.total_pairs, 2)
        self.assertEqual(res.ultra_clean_b0_clear_pairs, 0)

    def test_v18_fixture_invariants(self):
        path = Path(__file__).resolve().parents[1] / "tools" / "research" / "v18_hrv_sleep_activity_fixtures.json"
        data = json.loads(path.read_text(encoding="utf-8"))
        self.assertFalse(data["binary_equivalence_assumed"])
        self.assertFalse(data["ecg_ground_truth_available"])
        self.assertEqual(data["n_valid_nights_ge4h"], 38)

        h = data["resting_hrv_by_tier_b0"]
        uc0 = h["ultra_clean|b0=0"]
        self.assertEqual(uc0["artifact_inflation_ratio"], 1.0)
        self.assertLessEqual(uc0["jump_gt250ms_pct"], 0.005)
        for tier in ("ultra_clean", "clean_expanded", "degraded_b5", "poor_sq"):
            self.assertGreater(h[f"{tier}|b0=1"]["artifact_inflation_ratio"], 2.0)
            self.assertGreater(
                h[f"{tier}|b0=1"]["jump_gt250ms_pct"],
                h[f"{tier}|b0=0"]["jump_gt250ms_pct"] * 15.0,
            )

        s = data["b0_resting_pair_summary"]
        self.assertLess(s["b0_pair_share_pct"], 2.0)
        self.assertGreater(s["b0_jump_share_pct"], 65.0)


if __name__ == "__main__":
    unittest.main()
