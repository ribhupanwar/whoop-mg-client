import json
import unittest
from pathlib import Path


class V34ClosureFixtureTests(unittest.TestCase):
    def test_v34_invariants(self):
        path = Path(__file__).resolve().parents[1] / "tools" / "research" / "v34_closure_fixtures.json"
        data = json.loads(path.read_text(encoding="utf-8"))

        self.assertFalse(data["binary_equivalence_assumed"])
        self.assertFalse(data["proprietary_weights_exported"])
        self.assertFalse(data["personal_data_exported"])

        ds = data["deep_scan_gt_64b"]
        self.assertEqual(
            ds["heartkey_sdk_count"] + ds["libm_count"] + ds["remaining_non_hk_non_libm_count"],
            ds["v34_ldr_only_bucket_count"],
        )
        self.assertEqual(ds["new_hidden_physio_algorithms_found"], 0)

        pr = data["pr_consolidation_774_804"]
        self.assertEqual(pr["pr_max"] - pr["pr_min"] + 1, pr["pr_count"])
        self.assertTrue(pr["all_mergeable"])
        self.assertEqual(pr["non_mergeable_count"], 0)
        self.assertEqual(len(pr["overlapping_files"]), 5)


if __name__ == "__main__":
    unittest.main()
