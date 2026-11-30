"""Synthetic tests for the paired wearable5 benchmark; no personal capture data."""
import importlib.util
from pathlib import Path
import unittest

path = Path(__file__).resolve().parents[1] / "tools" / "benchmark_wearable5_paired.py"
spec = importlib.util.spec_from_file_location("paired_benchmark", path)
module = importlib.util.module_from_spec(spec)
spec.loader.exec_module(module)


class PairedBenchmarkTests(unittest.TestCase):
    def row(self, night, spo2="96", whoop_spo2="97", windows="4",
            resp="16.8", whoop_resp="17.0", coverage="0.9"):
        return dict(night=night, strap_spo2_candidate=spo2, whoop_spo2=whoop_spo2,
                    spo2_windows=windows, strap_resp_rpm=resp,
                    whoop_resp_rpm=whoop_resp, rr_coverage=coverage)

    def test_metrics_and_sample_gate(self):
        rows = [self.row(str(i)) for i in range(12)]
        result = module.evaluate(rows)
        self.assertEqual(result["spo2"]["n"], 12)
        self.assertEqual(result["spo2"]["mae"], 1)
        self.assertTrue(result["spo2"]["eligible_for_comparison"])
        self.assertAlmostEqual(result["respiration"]["mae"], 0.2)

    def test_insufficient_windows_and_coverage(self):
        result = module.evaluate([self.row("a", windows="2", coverage="0.7")])
        self.assertEqual(result["spo2"]["n"], 0)
        self.assertEqual(result["respiration"]["n"], 0)
        self.assertEqual(result["spo2"]["excluded"]["insufficient_windows"], 1)

    def test_missing_pairs(self):
        result = module.evaluate([self.row("a", spo2="", resp="")])
        self.assertEqual(result["spo2"]["excluded"]["missing_pair"], 1)
        self.assertEqual(result["respiration"]["excluded"]["missing_pair"], 1)

    def test_duplicate_nights_rejected(self):
        with self.assertRaises(ValueError):
            module.evaluate([self.row("a"), self.row("a")])

    def test_nonfinite_rejected(self):
        with self.assertRaises(ValueError):
            module.evaluate([self.row("a", spo2="nan")])


if __name__ == "__main__":
    unittest.main()
