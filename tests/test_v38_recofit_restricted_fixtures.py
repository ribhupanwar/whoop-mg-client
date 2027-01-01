import json
import unittest
from pathlib import Path


class V38RecoFitAndMasterLedgerTests(unittest.TestCase):
    def test_v38_invariants(self):
        path = Path(__file__).resolve().parents[1] / "tools" / "research" / "v38_recofit_restricted_fixtures.json"
        data = json.loads(path.read_text(encoding="utf-8"))

        self.assertFalse(data["proprietary_weights_exported"])
        self.assertFalse(data["personal_data_exported"])
        self.assertFalse(data["android_54830_apk_present_locally"])

        rc = data["recofit_loso"]
        self.assertEqual(rc["n_recordings"], 99)
        self.assertEqual(rc["n_subjects"], 43)
        for emb_key in ("loso_64d", "loso_70d"):
            for pair in rc[emb_key]["pairs"].values():
                self.assertEqual(pair["n_in"] + pair["n_out"], rc["n_recordings"])
                self.assertGreater(pair["delta_pp"], 0.0)

        cd = data["cross_dataset_summary"]
        self.assertEqual(cd["mmfit_sets"] + cd["recofit_sets"], cd["total_sets"])
        self.assertEqual(cd["mmfit_subjects"] + cd["recofit_subjects"], cd["total_subjects"])
        self.assertTrue(cd["all_templates_positive_gain"])


if __name__ == "__main__":
    unittest.main()
