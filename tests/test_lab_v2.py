"""Unit tests for STRAP Physiological Intelligence Lab V2 shadow research modules."""

from __future__ import annotations

import math
import unittest

from whoop.records import RecordHeader, V26Waveform
from whoop.research_paired_lab import (
    acsm_hrr_running_vo2,
    binary_epoch_agreement,
    bootstrap_ci,
    decompose_boundary_vs_formula,
    healthspan_dependence_audit,
    noop_charge_recovery,
    noop_effort_strain_from_seconds,
    noop_ewma_baseline,
    noop_sleep_debt_min,
    paired_delta_ci,
    paired_stats,
    repeatability_summary,
    strap_banister_strain_from_seconds,
    strap_derived_strain_from_seconds,
    uth_passive_vo2,
    vo2_anchor_uncertainty,
    w5_day_strain_from_seconds,
    w5_debt_next_min,
    w5_recovery_whoop_formulas,
    w5_sleep_need_min,
    w5_sp_c2,
)
from whoop.research_r26_shadow import (
    V26PulseShadowEstimator,
    V26RespiratoryEvidenceMirror,
)
from whoop.research_v26_pulse import V26PulseEvidence
from whoop.titan_activity_intelligence import TitanPrediction
from whoop.titan_shadow_v2 import (
    accept_conformal_shadow,
    evaluate_gym_set_candidate_shadow,
    fit_conformal_open_set_gate,
    hyrox_station_readiness_audit,
)


def _make_v26_records(
    seconds: int,
    *,
    hr_bpm: float,
    resp_bpm: float = 15.0,
    amp_mod: float = 0.0,
    int_mod: float = 0.0,
    accel_g: float = 0.01,
    start_unix: int = 1_790_000_000,
) -> list[V26Waveform]:
    recs: list[V26Waveform] = []
    fs = 25.0
    for s in range(seconds):
        samples = []
        for k in range(25):
            t = s + k / fs
            env = 1.0 + amp_mod * math.sin(2.0 * math.pi * (resp_bpm / 60.0) * t)
            base = int_mod * math.sin(2.0 * math.pi * (resp_bpm / 60.0) * t)
            sig = base + env * 1200.0 * math.sin(2.0 * math.pi * (hr_bpm / 60.0) * t)
            samples.append(int(round(sig)))
        hdr = RecordHeader(version=26, flags=0x80, record_index=s, unix=start_unix + s, subsec_q15=0)
        recs.append(
            V26Waveform(
                header=hdr,
                samples=samples,
                saturated=False,
                dynamic_accel_g=accel_g,
                channel_state=1,
                morphology_pass=1,
                burst_seq=1,
                primary_flags_byte=0,
                aligned_tail_byte=0,
            )
        )
    return recs


class TestPairedLabPrimitives(unittest.TestCase):
    def test_paired_stats_preserves_missingness(self) -> None:
        st = paired_stats(
            "demo",
            [10.0, None, 22.0, 30.0],
            [10.0, 15.0, 20.0, None],
            tolerances=(1.0, 3.0),
        )
        self.assertEqual(st.n_total, 4)
        self.assertEqual(st.n_valid, 2)
        self.assertAlmostEqual(st.coverage, 2.0 / 3.0, places=4)
        self.assertAlmostEqual(st.mae, 1.0, places=4)
        self.assertAlmostEqual(st.bias, 1.0, places=4)
        self.assertEqual(st.within_tol_counts["<=1"], 1)
        self.assertEqual(st.within_tol_counts["<=3"], 2)
        self.assertEqual(st.missing_reasons["missing_prediction"], 1)
        self.assertEqual(st.missing_reasons["missing_reference"], 1)

    def test_bootstrap_ci_deterministic(self) -> None:
        vals = [1.0, 2.0, 3.0, 4.0, 5.0]
        self.assertEqual(bootstrap_ci(vals, n_boot=200, seed=7), bootstrap_ci(vals, n_boot=200, seed=7))
        d = paired_delta_ci([1.0, 1.0, 1.0], [3.0, 3.0, 3.0], n_boot=200, seed=7)
        self.assertAlmostEqual(d["mean_diff"], -2.0, places=4)
        self.assertEqual(d["a_wins"], 3)

    def test_binary_epoch_agreement_excludes_conflicts(self) -> None:
        ref = [(0, 60, "asleep"), (60, 120, "awake"), (90, 120, "asleep")]  # [90,120) conflicts
        pred = [(0, 60, "asleep"), (60, 90, "awake"), (90, 120, "awake")]
        res = binary_epoch_agreement(pred, ref, epoch_s=30)
        self.assertEqual(res["ref_conflict_seconds"], 30)
        self.assertEqual(res["epochs"], 3)
        self.assertEqual(res["accuracy"], 1.0)
        self.assertEqual(res["cohens_kappa"], 1.0)

    def test_score_models_on_identical_inputs(self) -> None:
        # Sleep performance SP-C2
        sp = w5_sp_c2(420.0, 480.0, 80.0)
        self.assertIsNotNone(sp)
        self.assertTrue(0.0 <= sp <= 100.0)
        # Sleep need chain
        debt = w5_debt_next_min(480.0, 420.0, 80.0, 10)
        self.assertAlmostEqual(debt, (9.0 / 14.0) * 60.0, places=4)
        need = w5_sleep_need_min(460.0, debt, 17.0, 20.0)
        self.assertAlmostEqual(need, 460.0 + debt + 51.0 - 20.0, places=4)
        self.assertGreater(noop_sleep_debt_min([400.0, 400.0, 400.0], 480.0), 0.0)
        # Recovery proxies
        hist = [55.0, 60.0, 58.0, 62.0, 57.0, 59.0, 61.0, 58.0, 60.0, 63.0]
        rec_w5 = w5_recovery_whoop_formulas(hist, 65.0, 88.0, 85.0)
        b_h = noop_ewma_baseline(hist)
        b_r = noop_ewma_baseline([55.0] * 10)
        rec_n = noop_charge_recovery(65.0, 53.0, b_h, b_r, sleep_perf_pct=88.0, skin_temp_dev_c=0.1)
        self.assertIsNotNone(rec_w5)
        self.assertIsNotNone(rec_n)
        # Strain models on identical 1-Hz HR stream
        secs = [(t, 145 if 100 <= t < 1900 else 70, True) for t in range(3600)]
        s_strap = strap_derived_strain_from_seconds(secs, 55.0, 190.0)
        s_ban = strap_banister_strain_from_seconds(secs, 55.0, 190.0)
        s_w5 = w5_day_strain_from_seconds(secs, 55.0, 190.0)
        s_ne = noop_effort_strain_from_seconds(secs, 55.0, 190.0, method="edwards")
        s_nb = noop_effort_strain_from_seconds(secs, 55.0, 190.0, method="banister")
        for val in (s_strap, s_ban, s_w5, s_ne, s_nb):
            self.assertIsNotNone(val)
            self.assertTrue(0.0 <= val <= 21.0)

    def test_boundary_vs_formula_exact_decomposition(self) -> None:
        res = decompose_boundary_vs_formula(
            detected_asleep_min=[400.0, 460.0, 380.0],
            oracle_asleep_min=[450.0, 450.0, 450.0],
            need_min=[480.0, 480.0, 480.0],
            consistency_pct=[80.0, 80.0, 80.0],
            ref_perf=[88.0, 88.0, 88.0],
        )
        self.assertEqual(res["n_paired"], 3)
        # Mean signed error identity: total == formula + boundary_propagated
        self.assertAlmostEqual(
            res["end_to_end"]["bias"],
            res["formula_only"]["bias"] + res["boundary_propagated"]["bias"],
            places=3,
        )

    def test_vo2_uncertainty_and_healthspan_dependence(self) -> None:
        self.assertAlmostEqual(uth_passive_vo2(190.0, 50.0), 58.14, places=2)
        self.assertIsNotNone(acsm_hrr_running_vo2(3.2, 160.0, 50.0, 190.0, 600.0, 0.0))
        u = vo2_anchor_uncertainty(resting_hr=50.0, max_hr=190.0, rhr_sd_bpm=2.0, hrmax_sd_bpm=3.0, speed_mps=3.2, mean_hr=160.0)
        self.assertFalse(u["lab_reference_available"])
        self.assertGreater(u["uth_sdc95"], 0.0)
        self.assertGreater(u["acsm_sdc95"], 0.0)
        self.assertEqual(repeatability_summary([45.0, 46.0, 44.0])["n"], 3)

        # Strongly correlated series should collapse effective independent contributors below 3
        x = [float(i) for i in range(40)]
        audit = healthspan_dependence_audit({
            "sleep_duration": x,
            "steps": [2.0 * v + 100.0 for v in x],
            "resting_heart_rate": [70.0 - 0.1 * v for v in x],
            "vo2_max": [None] * 40,
            "lean_body_mass": [None] * 40,
        })
        self.assertFalse(audit["age_output_available"])
        self.assertFalse(audit["pace_of_aging_available"])
        self.assertIn("vo2_max", audit["missing_contributors"])
        self.assertLess(audit["effective_independent_contributors"], 1.5)
        self.assertGreater(audit["naive_additive_variance_inflation_ratio"], 2.5)

    def test_healthspan_dependence_analytical_correlation(self) -> None:
        # Two zero-mean orthogonal vectors of equal magnitude; combining
        # half the first and sqrt(3)/2 of the second gives exact rho=0.5.
        x = [-1.0, -1.0, 1.0, 1.0] * 10
        z = [-1.0, 1.0, -1.0, 1.0] * 10
        y = [0.5 * a + math.sqrt(0.75) * b for a, b in zip(x, z)]
        audit = healthspan_dependence_audit({
            "sleep_duration": x,
            "steps": y,
            "resting_heart_rate": [70.0] * 40,
        })
        self.assertEqual(audit["effective_independent_contributors"], 1.6)
        self.assertEqual(audit["naive_additive_variance_inflation_ratio"], 1.5)
        expected = (1.0 + 1e-6) / ((1.0 + 1e-6) ** 2 - 0.25)
        self.assertEqual(audit["vif"], {
            "sleep_duration": round(expected, 3),
            "steps": round(expected, 3),
        })

    def test_healthspan_dependence_missing_and_collinear(self) -> None:
        x = [float(i) for i in range(40)]
        audit = healthspan_dependence_audit({
            "sleep_duration": x,
            "steps": [-v if i != 2 else None for i, v in enumerate(x)],
        })
        self.assertEqual(audit["complete_case_days"], 39)
        self.assertEqual(audit["effective_independent_contributors"], 1.0)
        self.assertEqual(audit["naive_additive_variance_inflation_ratio"], 2.0)
        expected = (1.0 + 1e-6) / ((1.0 + 1e-6) ** 2 - 1.0)
        self.assertEqual(audit["vif"], {
            "sleep_duration": round(expected, 3),
            "steps": round(expected, 3),
        })
        missing = healthspan_dependence_audit({
            "sleep_duration": x[:20] + [None] * 20,
            "steps": [None] * 20 + x[20:],
        })
        self.assertEqual(missing["complete_case_days"], 0)
        self.assertIsNone(missing["effective_independent_contributors"])
        self.assertIsNone(missing["naive_additive_variance_inflation_ratio"])
        self.assertEqual(missing["vif"], {})


class TestR26Shadow(unittest.TestCase):
    def test_parabolic_refinement_beats_integer_lag(self) -> None:
        # 61.2 bpm -> exact lag = 1500/61.2 = 24.51 samples (between integer lags 24 and 25!)
        recs = _make_v26_records(12, hr_bpm=61.2, accel_g=0.01)
        base = V26PulseEvidence()
        sh = V26PulseShadowEstimator(enable_parabolic=True, enable_subharmonic_guard=True)
        for r in recs:
            base.ingest(r)
            sh.ingest(r)
        self.assertIsNotNone(base.candidate)
        self.assertIsNotNone(sh.candidate)
        self.assertLess(abs(sh.candidate.bpm - 61.2), abs(base.candidate.bpm - 61.2))

    def test_respiratory_parabolic_interpolation_and_motion_gate(self) -> None:
        # 14.6 rpm sits off bin 10 (15.0 rpm) so bin 10 wins strictly, showing quantization vs parabolic fix
        recs = _make_v26_records(40, hr_bpm=60.0, resp_bpm=14.6, amp_mod=0.35, int_mod=500.0, accel_g=0.01)
        m_base = V26RespiratoryEvidenceMirror(interpolate_peak=False)
        m_sh = V26RespiratoryEvidenceMirror(interpolate_peak=True)
        for r in recs:
            m_base.ingest(r)
            m_sh.ingest(r)
        self.assertEqual(len(m_base.accepted_bursts), 1)
        self.assertEqual(len(m_sh.accepted_bursts), 1)
        self.assertLess(
            abs(m_sh.accepted_bursts[0].breaths_per_min - 14.6),
            abs(m_base.accepted_bursts[0].breaths_per_min - 14.6),
        )
        # Motion above 0.10 g must reset the respiratory burst
        noisy = _make_v26_records(40, hr_bpm=60.0, resp_bpm=14.6, amp_mod=0.35, int_mod=500.0, accel_g=0.25)
        m_noisy = V26RespiratoryEvidenceMirror(max_accel_g=0.10)
        for r in noisy:
            m_noisy.ingest(r)
        self.assertEqual(len(m_noisy.accepted_bursts), 0)


class TestTitanShadowV2(unittest.TestCase):
    def test_conformal_open_set_gate(self) -> None:
        cal_preds = [
            TitanPrediction("walking", "walking", 0.90, 0.70, 0.90, 1.1, None) for _ in range(12)
        ] + [
            TitanPrediction("walking", "walking", 0.75, 0.50, 0.75, 1.6, None) for _ in range(3)
        ]
        gate = fit_conformal_open_set_gate(cal_preds, ["walking"] * 15, alpha=0.10)
        good = TitanPrediction("walking", "walking", 0.88, 0.65, 0.88, 1.2, None)
        ood = TitanPrediction(None, "walking", 0.35, 0.05, 0.35, 4.5, "ood_z_radius")
        self.assertTrue(accept_conformal_shadow(good, gate)[0])
        self.assertFalse(accept_conformal_shadow(ood, gate)[0])

    def test_gym_false_set_suppression_gate(self) -> None:
        # Quiet low-energy wrist wiggle fails dynamic RMS floor
        n = 500
        low = [0.03 * math.sin(2 * math.pi * 0.5 * i / 50.0) for i in range(n)]
        d_low = evaluate_gym_set_candidate_shadow(
            low, [0.0] * n, [1.0] * n, hz=50.0, rep_count=5,
            diagnostics={"is_periodic_set": True, "acf": 0.7, "ibi_cv": 0.1},
        )
        self.assertFalse(d_low.accepted)
        self.assertEqual(d_low.reason, "low_dynamic_energy")
        # Clean high-energy periodic set passes
        hi = [0.5 * math.sin(2 * math.pi * 0.5 * i / 50.0) for i in range(n)]
        d_hi = evaluate_gym_set_candidate_shadow(
            hi, [0.0] * n, [1.0] * n, hz=50.0, rep_count=5,
            diagnostics={"is_periodic_set": True, "acf": 0.8, "ibi_cv": 0.08},
        )
        self.assertTrue(d_hi.accepted)

    def test_hyrox_readiness_blocks_insufficient_labels(self) -> None:
        sess = [{"subject_id": "s1", "start": 0, "end": 100, "phases": [{"start": 0, "end": 60, "label": "wall_ball"}]}]
        audit = hyrox_station_readiness_audit(sess)
        self.assertFalse(audit["new_station_classifier_permitted"])
        self.assertTrue(audit["shadow_mode_required"])
        self.assertEqual(audit["unmarked_seconds"], 40)


if __name__ == "__main__":
    unittest.main()
