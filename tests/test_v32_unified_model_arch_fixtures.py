import json
import unittest
from pathlib import Path


class V32UnifiedModelArchFixtureTests(unittest.TestCase):
    def test_v32_invariants(self):
        path = Path(__file__).resolve().parents[1] / "tools" / "research" / "v32_unified_model_arch_fixtures.json"
        data = json.loads(path.read_text(encoding="utf-8"))

        self.assertFalse(data["binary_equivalence_assumed"])
        self.assertFalse(data["proprietary_weights_exported"])

        mb = data["model_b_resolution"]
        self.assertFalse(mb["is_separate_model"])
        self.assertEqual(mb["external_ptr_refs_outside_0x0bb348"], 0)
        self.assertEqual(mb["conv1"]["out_ch"], mb["conv2"]["in_ch"])
        self.assertEqual(mb["conv2"]["out_ch"] * mb["conv2"]["out_len"], mb["flattened_out_floats"])
        self.assertEqual(mb["model_a_total_fp16_params_incl_conv"], 42757 + 330)

        self.assertEqual(len(data["models"]), data["unified_ml_models_count"])
        self.assertEqual(data["classical_estimators_count"], 3)


if __name__ == "__main__":
    unittest.main()
