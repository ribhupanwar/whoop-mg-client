import json
import math
import unittest
from pathlib import Path

from whoop.gym_exercise_intelligence import ExerciseKind, classify_exercise_window


def _synth_curl(n: int = 120):
    ax = [0.1 + 0.35 * math.sin(2.0 * math.pi * i / 30.0) for i in range(n)]
    ay = [0.2 + 0.55 * math.sin(2.0 * math.pi * i / 30.0) for i in range(n)]
    az = [0.85 + 0.25 * math.cos(2.0 * math.pi * i / 30.0) for i in range(n)]
    gx = [40.0 * math.cos(2.0 * math.pi * i / 30.0) for i in range(n)]
    gy = [15.0 * math.sin(2.0 * math.pi * i / 30.0) for i in range(n)]
    gz = [10.0 * math.cos(2.0 * math.pi * i / 30.0) for i in range(n)]
    return ax, ay, az, gx, gy, gz


class V37RestrictedAutoDetectTests(unittest.TestCase):
    def test_empty_allowed_returns_unknown(self):
        ax, ay, az, gx, gy, gz = _synth_curl()
        kind, conf = classify_exercise_window(ax, ay, az, gx, gy, gz, allowed_exercises=frozenset())
        self.assertEqual(kind, ExerciseKind.UNKNOWN)
        self.assertEqual(conf, 0.0)

    def test_restricted_constrains_output_and_tie_breaks(self):
        ax, ay, az, gx, gy, gz = _synth_curl()
        allowed = frozenset({ExerciseKind.SQUAT, ExerciseKind.PUSH_UP})
        kind, conf = classify_exercise_window(
            ax, ay, az, gx, gy, gz, allowed_exercises=allowed, min_similarity=0.0
        )
        self.assertIn(kind, allowed)
        self.assertGreater(conf, 0.0)

    def test_unrestricted_default_matches_explicit_none(self):
        ax, ay, az, gx, gy, gz = _synth_curl()
        self.assertEqual(
            classify_exercise_window(ax, ay, az, gx, gy, gz),
            classify_exercise_window(ax, ay, az, gx, gy, gz, allowed_exercises=None),
        )

    def test_high_similarity_gate_rejects_out_of_template(self):
        ax, ay, az, gx, gy, gz = _synth_curl()
        kind, _ = classify_exercise_window(
            ax, ay, az, gx, gy, gz,
            allowed_exercises=frozenset({ExerciseKind.PUSH_UP}),
            min_similarity=0.9999,
        )
        self.assertEqual(kind, ExerciseKind.UNKNOWN)

    def test_v37_mmfit_fixture_invariants(self):
        path = Path(__file__).resolve().parents[1] / "tools" / "research" / "v37_restricted_autodetect_fixtures.json"
        data = json.loads(path.read_text(encoding="utf-8"))
        self.assertFalse(data["proprietary_weights_exported"])
        self.assertFalse(data["personal_data_exported"])
        for emb_key in ("loso_64d", "loso_70d"):
            for r in data["mmfit_loso"][emb_key]["templates"].values():
                self.assertEqual(r["n_in"] + r["n_out"], data["mmfit_loso"]["n_sets"])
                self.assertGreater(r["delta_pp"], 0.0)
                self.assertEqual(r["subjects_improved_or_tied"], "6/6")
        self.assertEqual(data["min_rep_sweep"]["3"]["active_recall_pct"], 100.0)
        self.assertLess(data["min_rep_sweep"]["5"]["active_recall_pct"], data["min_rep_sweep"]["3"]["active_recall_pct"])


if __name__ == "__main__":
    unittest.main()
