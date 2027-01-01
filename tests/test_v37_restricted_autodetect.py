import json
import math
import unittest
from pathlib import Path

from whoop.gym_exercise_intelligence import (
    AutoDetectionMode,
    ExerciseFamily,
    ExerciseKind,
    RestCountdownTimer,
    SetEffortRPE,
    analyze_gym_session,
    classify_canonical_shadow_56d,
    classify_exercise_window,
    classify_hierarchical_shadow_65d,
    classify_shadow_70d,
    compute_manual_set_volume_kg,
)


def _synth_curl(n: int = 120):
    ax = [0.1 + 0.35 * math.sin(2.0 * math.pi * i / 30.0) for i in range(n)]
    ay = [0.2 + 0.55 * math.sin(2.0 * math.pi * i / 30.0) for i in range(n)]
    az = [0.85 + 0.25 * math.cos(2.0 * math.pi * i / 30.0) for i in range(n)]
    gx = [40.0 * math.cos(2.0 * math.pi * i / 30.0) for i in range(n)]
    gy = [15.0 * math.sin(2.0 * math.pi * i / 30.0) for i in range(n)]
    gz = [10.0 * math.cos(2.0 * math.pi * i / 30.0) for i in range(n)]
    return ax, ay, az, gx, gy, gz


def _synth_session(reps: int = 5, hz: int = 50):
    # 5 clean periodic curl-like reps followed by rest
    n_rep = int(1.6 * hz)
    ax, ay, az, gx, gy, gz = [], [], [], [], [], []
    for _ in range(reps):
        for i in range(n_rep):
            ph = 2.0 * math.pi * i / n_rep
            ax.append(0.15 + 0.45 * math.sin(ph))
            ay.append(0.30 + 0.65 * math.sin(ph))
            az.append(0.85 + 0.30 * math.cos(ph))
            gx.append(60.0 * math.cos(ph))
            gy.append(20.0 * math.sin(ph))
            gz.append(15.0 * math.cos(ph))
    return ax, ay, az, gx, gy, gz


class V37RestrictedAutoDetectTests(unittest.TestCase):
    def test_empty_allowed_returns_unknown(self):
        ax, ay, az, gx, gy, gz = _synth_curl()
        kind, conf = classify_exercise_window(ax, ay, az, gx, gy, gz, allowed_exercises=frozenset())
        self.assertEqual(kind, ExerciseKind.UNKNOWN)
        self.assertEqual(conf, 0.0)
        self.assertEqual(
            classify_shadow_70d(ax, ay, az, gx, gy, gz, allowed_exercises=frozenset()),
            (ExerciseKind.UNKNOWN, 0.0),
        )
        self.assertEqual(
            classify_canonical_shadow_56d(ax, ay, az, gx, gy, gz, allowed_exercises=frozenset()),
            (ExerciseKind.UNKNOWN, 0.0),
        )
        self.assertEqual(
            classify_hierarchical_shadow_65d(ax, ay, az, gx, gy, gz, allowed_exercises=frozenset()),
            (ExerciseFamily.UNKNOWN, ExerciseKind.UNKNOWN, 0.0),
        )

    def test_restricted_constrains_output_and_tie_breaks(self):
        ax, ay, az, gx, gy, gz = _synth_curl()
        allowed = frozenset({ExerciseKind.SQUAT, ExerciseKind.PUSH_UP})
        kind, conf = classify_exercise_window(
            ax, ay, az, gx, gy, gz, allowed_exercises=allowed, min_similarity=0.0
        )
        self.assertIn(kind, allowed)
        self.assertGreater(conf, 0.0)
        k70, _ = classify_shadow_70d(
            ax, ay, az, gx, gy, gz, allowed_exercises=allowed, min_score=0.0
        )
        self.assertIn(k70, allowed)
        k56, _ = classify_canonical_shadow_56d(
            ax, ay, az, gx, gy, gz, allowed_exercises=allowed, reject_sim=0.0, reject_margin=0.0
        )
        self.assertIn(k56, allowed | {ExerciseKind.UNKNOWN})
        _, k65, _ = classify_hierarchical_shadow_65d(
            ax, ay, az, gx, gy, gz, allowed_exercises=allowed
        )
        self.assertIn(k65, allowed | {ExerciseKind.UNKNOWN})

    def test_unrestricted_default_matches_explicit_none(self):
        ax, ay, az, gx, gy, gz = _synth_curl()
        self.assertEqual(
            classify_exercise_window(ax, ay, az, gx, gy, gz),
            classify_exercise_window(ax, ay, az, gx, gy, gz, allowed_exercises=None),
        )
        self.assertEqual(
            classify_shadow_70d(ax, ay, az, gx, gy, gz),
            classify_shadow_70d(ax, ay, az, gx, gy, gz, allowed_exercises=None),
        )
        self.assertEqual(
            classify_canonical_shadow_56d(ax, ay, az, gx, gy, gz),
            classify_canonical_shadow_56d(ax, ay, az, gx, gy, gz, allowed_exercises=None),
        )
        self.assertEqual(
            classify_hierarchical_shadow_65d(ax, ay, az, gx, gy, gz),
            classify_hierarchical_shadow_65d(ax, ay, az, gx, gy, gz, allowed_exercises=None),
        )

    def test_high_similarity_gate_rejects_out_of_template(self):
        ax, ay, az, gx, gy, gz = _synth_curl()
        kind, _ = classify_exercise_window(
            ax, ay, az, gx, gy, gz,
            allowed_exercises=frozenset({ExerciseKind.PUSH_UP}),
            min_similarity=0.9999,
        )
        self.assertEqual(kind, ExerciseKind.UNKNOWN)
        k70, _ = classify_shadow_70d(
            ax, ay, az, gx, gy, gz,
            allowed_exercises=frozenset({ExerciseKind.PUSH_UP}),
            min_score=0.9999,
        )
        self.assertEqual(k70, ExerciseKind.UNKNOWN)

    def test_analyze_gym_session_modes_and_hook(self):
        ax, ay, az, gx, gy, gz = _synth_session(reps=5, hz=50)
        off = analyze_gym_session(
            ax, ay, az, gx, gy, gz, sample_rate_hz=50.0,
            auto_detection_mode=AutoDetectionMode.OFF,
        )
        self.assertEqual(off.sets, [])
        self.assertEqual(off.total_reps, 0)

        # RESTRICTED fails closed when template is missing or empty
        self.assertEqual(
            analyze_gym_session(
                ax, ay, az, gx, gy, gz, sample_rate_hz=50.0,
                auto_detection_mode=AutoDetectionMode.RESTRICTED, allowed_exercises=None,
            ).sets,
            [],
        )
        self.assertEqual(
            analyze_gym_session(
                ax, ay, az, gx, gy, gz, sample_rate_hz=50.0,
                auto_detection_mode=AutoDetectionMode.RESTRICTED, allowed_exercises=frozenset(),
            ).sets,
            [],
        )

        # ON ignores leftover template and preserves exact default parity
        base = analyze_gym_session(ax, ay, az, gx, gy, gz, sample_rate_hz=50.0)
        explicit_on = analyze_gym_session(
            ax, ay, az, gx, gy, gz, sample_rate_hz=50.0,
            auto_detection_mode=AutoDetectionMode.ON,
            allowed_exercises=frozenset({ExerciseKind.PUSH_UP}),
        )
        self.assertEqual(base, explicit_on)

        hooked = []
        allowed = frozenset({ExerciseKind.SQUAT, ExerciseKind.PUSH_UP})
        res = analyze_gym_session(
            ax, ay, az, gx, gy, gz, sample_rate_hz=50.0,
            auto_detection_mode=AutoDetectionMode.RESTRICTED,
            allowed_exercises=allowed,
            on_set_detected=hooked.append,
        )
        self.assertEqual(hooked, res.sets)
        for seg in res.sets:
            self.assertIn(seg.exercise, allowed | {ExerciseKind.UNKNOWN})
            self.assertIn(seg.shadow_70d_exercise, allowed | {ExerciseKind.UNKNOWN})
            self.assertIn(seg.shadow_canonical_exercise, allowed | {ExerciseKind.UNKNOWN})
            self.assertIn(seg.shadow_hierarchical_exercise, allowed | {ExerciseKind.UNKNOWN})

    def test_p1_rpe_per_side_and_rest_countdown(self):
        self.assertEqual(SetEffortRPE(10).rir, 0)
        self.assertEqual(SetEffortRPE(8).rir, 2)
        self.assertEqual(SetEffortRPE(1).rir, 9)
        for bad in (0, 11, -1, True, 7.5):
            with self.assertRaises(ValueError):
                SetEffortRPE(bad)  # type: ignore[arg-type]

        self.assertEqual(compute_manual_set_volume_kg(10, 20.0, per_side=False), 200.0)
        self.assertEqual(compute_manual_set_volume_kg(10, 20.0, per_side=True), 400.0)
        self.assertEqual(
            compute_manual_set_volume_kg(20, 20.0, per_side=True, unilateral_alternating_already_doubled=True),
            400.0,
        )

        t = RestCountdownTimer(20)
        events = []
        for _ in range(25):
            events.extend(t.tick(1))
        self.assertEqual(events, ["warning_15s", "countdown_3s", "countdown_2s", "countdown_1s", "complete"])
        self.assertEqual(t.remaining_seconds, 0)
        t.reset(10)
        self.assertEqual(t.remaining_seconds, 10)
        self.assertEqual(t.tick(10), ["countdown_3s", "countdown_2s", "countdown_1s", "complete"])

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
        audit = data["production_path_audit"]
        self.assertEqual(audit["parity_unrestricted_mismatches"], 0)
        for ds_name in ("mmfit", "recofit"):
            for row in audit["fixed_template_70d"][ds_name].values():
                self.assertAlmostEqual(row["oot_false_accept_pct"] + row["oot_unknown_reject_pct"], 100.0, places=2)


if __name__ == "__main__":
    unittest.main()
