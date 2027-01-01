import json
import unittest
from pathlib import Path


class V35Whoop584DeltaFixtureTests(unittest.TestCase):
    def test_v35_invariants(self):
        path = Path(__file__).resolve().parents[1] / "tools" / "research" / "v35_whoop_584_delta_fixtures.json"
        data = json.loads(path.read_text(encoding="utf-8"))

        self.assertFalse(data["proprietary_weights_exported"])
        self.assertTrue(data["auth_drm_payment_excluded"])
        self.assertFalse(data["personal_data_exported"])

        # Artifact inventory integrity.
        arts = data["artifacts"]
        self.assertTrue(arts["ios_578"]["present"])
        self.assertTrue(arts["ios_583"]["present"])
        self.assertTrue(arts["ios_584"]["present"])
        self.assertFalse(arts["android_54830"]["present"])
        self.assertGreater(arts["ios_584"]["main_bin_bytes"], arts["ios_583"]["main_bin_bytes"])
        self.assertGreater(arts["ios_583"]["main_bin_bytes"], arts["ios_578"]["main_bin_bytes"])

        # ProxyExercises multiplicity sums exactly to 281.
        self.assertEqual(sum(data["proxy_exercises_list_lengths"].values()), data["proxy_exercises_total_keys"])
        self.assertEqual(data["proxy_exercises_total_keys"], 281)

        # STRAP default minRepsPerSet matches WHOOP 5.84.0 default = 3.
        caps = {c["id"]: c for c in data["new_584_capabilities"]}
        self.assertEqual(caps["minimum_rep_threshold"]["default_reps"], 3)
        self.assertEqual(caps["minimum_rep_threshold"]["strap_status"], "ALREADY_IMPLEMENTED_DEFAULT")
        self.assertEqual(caps["auto_detection_mode_restricted"]["modes"], ["off", "on", "restricted"])


if __name__ == "__main__":
    unittest.main()
