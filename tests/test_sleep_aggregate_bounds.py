import itertools
import unittest
import json
from pathlib import Path
import subprocess
import sys
import tempfile

from tools.analyze_sleep_export import aggregate_stage_bounds


class AggregateStageBoundsTests(unittest.TestCase):
    def test_truncated_window_has_bounds_not_inferred_epochs(self):
        result = aggregate_stage_bounds(dict(wake=5, light=11, deep=6, rem=8),
                                        100, 130, 102, 125)
        self.assertEqual(result["common_seconds"], 23)
        self.assertEqual(result["stage_bounds"]["light"],
                         dict(common_min_seconds=4, common_max_seconds=11,
                              outside_min_seconds=0, outside_max_seconds=7))
        self.assertEqual(result["stage_bounds"]["restorative"]["common_min_seconds"], 7)
        self.assertIn("epoch agreement unknown", result["method"])

    def test_complete_and_disjoint_windows(self):
        totals = dict(wake=0, light=3, deep=1, rem=2)
        full = aggregate_stage_bounds(totals, 4, 10, 4, 10)
        none = aggregate_stage_bounds(totals, 4, 10, 10, 10)
        self.assertEqual(full["stage_bounds"]["light"]["common_min_seconds"], 3)
        self.assertEqual(none["stage_bounds"]["deep"]["common_max_seconds"], 0)
        self.assertEqual(none["stage_bounds"]["deep"]["outside_min_seconds"], 1)

    def test_rounding_is_constrained_by_other_stages(self):
        result = aggregate_stage_bounds(dict(wake=1, light=1, deep=1, rem=1),
                                        0, 8, 0, 8, tolerance=1)
        for stage in ("wake", "light", "deep", "rem"):
            self.assertEqual(result["stage_bounds"][stage]["common_min_seconds"], 2)
        self.assertEqual(result["stage_bounds"]["restorative"]["common_min_seconds"], 4)

    def test_impossible_or_malformed_inputs_are_rejected(self):
        cases = [
            (dict(wake=True, light=1, deep=1, rem=1), 0, 4, 0, 4, 0),
            (dict(wake=1, light=1, deep=1, rem=1), 0, 6, 0, 6, 0),
            (dict(wake=1, light=1, deep=1, rem=1), 0, 4, -1, 4, 0),
            (dict(wake=1, light=1, deep=1, rem=1), 0, 4, 0, 4, 61),
            (dict(wake=1, light=1, deep=1), 0, 4, 0, 4, 0),
        ]
        for args in cases:
            with self.subTest(args=args), self.assertRaises(ValueError):
                aggregate_stage_bounds(*args)

    def test_bounds_match_exhaustive_tiny_reference(self):
        names = ("wake", "light", "deep", "rem")
        candidates = [labels for labels in itertools.product(names, repeat=5)
                      if all(abs(labels.count(k)-1) <= 1 for k in names)]
        result = aggregate_stage_bounds(dict.fromkeys(names, 1), 0, 5, 1, 4, 1)
        for name in (*names, "restorative"):
            group = {"deep", "rem"} if name == "restorative" else {name}
            common = [sum(x in group for x in labels[1:4]) for labels in candidates]
            outside = [sum(x in group for x in labels[:1] + labels[4:]) for labels in candidates]
            self.assertEqual(result["stage_bounds"][name], dict(
                common_min_seconds=min(common), common_max_seconds=max(common),
                outside_min_seconds=min(outside), outside_max_seconds=max(outside)))



    def test_cli_reports_common_bounds_from_an_aggregate_only_input(self):
        with tempfile.TemporaryDirectory() as d:
            csv_path = Path(d) / "synthetic.csv"
            json_path = Path(d) / "aggregate.json"
            csv_path.write_text(
                "window_start_unix,window_end_unix,algorithm_version,unix,heart_rate_bpm,"
                "rr_ms,dynamic_accel_g,estimated_stage,band_state,hr_quality_flags\n"
                "100,106,1,101,60,,0.005,light,2,0\n", encoding="utf8")
            json_path.write_text(json.dumps(dict(wake=1, light=3, deep=2, rem=2)), encoding="utf8")
            script = Path(__file__).resolve().parents[1] / "tools" / "analyze_sleep_export.py"
            args = [sys.executable, "-B", str(script), str(csv_path),
                    "--reference-start", "1970-01-01T00:01:40+00:00",
                    "--reference-end", "1970-01-01T00:01:48+00:00",
                    "--reference-stage-totals", str(json_path)]
            result = subprocess.run(args, capture_output=True, text=True, check=True)
            report = json.loads(result.stdout)["reference_stage_aggregate_bounds"]
            self.assertEqual(report["common_seconds"], 6)
            self.assertEqual(report["stage_bounds"]["light"]["common_min_seconds"], 1)
            json_path.write_text('{"wake":1,"light":3,"deep":2,"rem":2,"wake":1}', encoding="utf8")
            bad = subprocess.run(args, capture_output=True, text=True)
            self.assertEqual(bad.returncode, 2)
            self.assertIn("duplicate reference stage total", bad.stderr)


if __name__ == "__main__":
    unittest.main()
