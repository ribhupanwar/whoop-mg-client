import json
import unittest
from pathlib import Path


class V30ModelDFixtureTests(unittest.TestCase):
    def test_v30_invariants(self):
        path = Path(__file__).resolve().parents[1] / "tools" / "research" / "v30_model_d_and_sigproc_fixtures.json"
        data = json.loads(path.read_text(encoding="utf-8"))

        self.assertFalse(data["binary_equivalence_assumed"])
        self.assertFalse(data["proprietary_weights_exported"])
        self.assertFalse(data["personal_data_exported"])

        # Model D proper full binary tree invariant: L = I + T
        md = data["model_d_temporal_gbdt"]
        self.assertEqual(md["leaves"] - md["internal_nodes"], md["trees"])
        self.assertEqual(md["root_non_leaf_trees"], md["trees"])
        self.assertEqual(sum(md["splits_by_lag"].values()), md["internal_nodes"])
        self.assertEqual(md["frame_size_floats"] * md["temporal_frames"], md["total_feature_slots"])
        self.assertEqual(md["frame_size_floats"] * 4, md["frame_size_bytes"])
        self.assertEqual(md["gate_inner32_max_inclusive"], 239)

        # Symbolic entropy invariant: log2(ordinal_levels ** embedding_dim) == norm_divisor
        ent = data["symbolic_entropy_0x0ab5f0"]
        self.assertEqual(ent["ordinal_levels"] ** ent["embedding_dim"], ent["histogram_bins"])
        self.assertEqual(2 ** int(ent["norm_divisor"]), ent["histogram_bins"])
        self.assertEqual(ent["window_samples"] - ent["lags_samples"][-1], ent["triples_count"])

        # inner[32] 50.44.1.0 telemetry cross-check sums exactly
        i32 = data["inner32_5044_crosscheck"]
        self.assertEqual(sum(b["n"] for b in i32["buckets"].values()), i32["n_total"])
        self.assertEqual(i32["inner_offset"], 32)
        self.assertFalse(i32["discontinuity_at_239_240"])
        self.assertEqual(i32["buckets"]["0..119"]["sq_poor_pct"], 0.0)
        self.assertEqual(i32["buckets"]["120..199"]["sq_poor_pct"], 0.0)

        # 1-hop external callee audit sums to 91
        ext = data["ext_1hop_audit"]
        self.assertEqual(sum(ext["by_64k_file_offset"].values()), ext["total_ext_1hop_callees"])
        self.assertEqual(ext["total_ext_1hop_callees"], 91)

        # 345-fn SIGPROC coverage accounting
        cov = data["sigproc_345_coverage"]
        self.assertEqual(cov["v29_documented_count"] + cov["v30_new_count"], cov["v30_documented_count"])
        self.assertEqual(cov["v29_documented_bytes"] + cov["v30_new_bytes"], cov["v30_documented_bytes"])
        self.assertAlmostEqual(100.0 * cov["v30_documented_bytes"] / cov["total_bytes"], cov["v30_documented_byte_pct"], places=1)


if __name__ == "__main__":
    unittest.main()
