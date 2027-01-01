import json
import unittest
from pathlib import Path


class Fw5044DeepDiffFixtureTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls) -> None:
        path = Path(__file__).resolve().parents[1] / "tools" / "research" / "fw5044_diff_fixtures.json"
        cls.data = json.loads(path.read_text(encoding="utf-8"))

    def test_safety_and_provenance_flags(self):
        self.assertFalse(self.data["proprietary_weights_exported"])
        self.assertFalse(self.data["personal_data_exported"])
        self.assertFalse(self.data["bypass_mechanism_analyzed"])
        self.assertFalse(self.data["internal_qp_signals_promoted_to_ble"])

    def test_artifact_container_header_math(self):
        for art in self.data["artifacts"].values():
            self.assertEqual(art["size_bytes"] - art["payload_bytes"], 512)
            self.assertEqual(art["vma_offset_from_file"], "0x49000")
        self.assertEqual(
            self.data["artifacts"]["target_50_44_1_0"]["sha256"],
            "693bde4b6d7f813bae6f1f1cba4b544c85eb80df3b01d6e37626fea6a66db070",
        )

    def test_hr_rnn_architecture_invariants(self):
        hr = self.data["hr_model_overhaul"]["hr_rnn_feature_map"]
        self.assertEqual(hr["base_features"] + hr["extra_tbb_features"], hr["total_mapped_features"])
        self.assertEqual(hr["total_mapped_features"], 170)
        self.assertTrue(hr["total_mapped_features_already_in_50_41"])
        self.assertTrue(hr["pr786_gbdt_removed_in_50_44"])
        self.assertEqual(hr["gbdt_base_score_0x3efa1c3f_count_50_44"], 0)
        self.assertEqual(hr["gbdt_prologue_count_50_44"], 0)
        self.assertEqual(hr["model_a_mnemonic_sim"], 1.0)
        self.assertLess(hr["base_features"], hr["base_features_50_41"])
        self.assertLess(self.data["hr_model_overhaul"]["pdaf_to_edmp_delta_bytes"], -200_000)

    def test_confirmed_cohorts_and_utilization_audit(self):
        c = self.data["confirmed_firmware_cohorts"]
        self.assertEqual(c["50.41.1.0"]["raw_r18_rows"], 0)
        self.assertEqual(c["50.43.1.0"]["raw_r18_rows"], 0)
        c44 = c["50.44.1.0"]
        self.assertEqual(c44["hr_rr_n_sq_le_m5_2"] + c44["hr_rr_n_sq_gt_m5_2"], c44["hr_rr_pairs"])
        self.assertLess(c44["hr_rr_mae_sq_le_m5_2_bpm"], c44["hr_rr_mae_sq_gt_m5_2_bpm"])
        self.assertEqual(c["diag_nov28_provenance"], "UNATTRIBUTED_MIXED_PRE_AND_POST_20261120")
        u = self.data["pr_utilization_audit_774_809"]
        self.assertEqual(
            u["merged"] + u["open_swift_or_swift_python"] + u["open_python_only"] + u["open_docs_fixtures_only"],
            u["total"],
        )

    def test_phase5_non_overlapping_halves_and_subset_audit(self):
        ov = self.data["phase5_validation"]["overlap_check"]
        self.assertEqual(ov["shared_unix"], ov["diag_extracted_rows"])
        self.assertEqual(ov["diag_nov28_rows"] - ov["shared_unix"], ov["non_overlapping_extra_rows"])
        halves = self.data["phase5_validation"]["diag_nov28_chronological_halves"]
        self.assertEqual(halves["half1"]["n"] + halves["half2"]["n"], ov["diag_nov28_rows"])
        for h in halves.values():
            self.assertEqual(sum(h["spo2_kind"].values()), h["n"])
            self.assertGreater(h["hr0_auc_neg_skin_temp"], 0.70)
            self.assertLess(h["hr0_auc_abs_aux_dt"], 0.50)

    def test_unchanged_sigproc_and_new_diagnostics(self):
        for entry in self.data["unchanged_sigproc_similarity"].values():
            self.assertGreater(entry["norm_sim"], 0.94)
        diag = self.data["new_50_44_diagnostics"]
        self.assertEqual(diag["vled_min_volts"], 3.5)
        self.assertTrue(diag["wear_detect_v5_logging_only"])
        self.assertEqual(diag["wear_detect_v4_minus40_hits_within_16kb"], 0)
        self.assertEqual(diag["wear_detect_v5_minus40_fallback"], 0.001)
        self.assertEqual(diag["spectral_helper_0x0bf29c_new_scale"], 3.0)

    def test_function_level_coverage_audit_invariants(self):
        aud = self.data["function_level_coverage_audit"]
        self.assertEqual(sum(aud["classified_counts"].values()), aud["bl_sigproc_50_41_count"])
        self.assertEqual(aud["bl_sigproc_50_41_count"], 341)
        self.assertEqual(sum(aud["classified_bytes"].values()), aud["bl_sigproc_50_41_bytes"])
        self.assertEqual(aud["bl_sigproc_50_41_bytes"], 126738)
        self.assertEqual(
            aud["removed_or_major_rewrite_classified"],
            aud["classified_counts"]["REMOVED_OR_MAJOR_REWRITE"],
        )
        u = aud["unmatched_50_44_shifted_band"]
        self.assertEqual(
            u["non_physio_rrq_hlp_excluded"]
            + u["physio_hr_refactor_or_wd_v5"]
            + u["small_integer_stubs"],
            u["total"],
        )
        self.assertTrue(aud["rrq_hlp_excluded_from_physio"])
        self.assertFalse(aud["claims_exhaustive_semantic_understanding"])

    def test_advanced_rd_targets_1_to_10_invariants(self):
        rd = self.data["advanced_rd_targets_1_to_10"]
        self.assertTrue(rd["wd_v5_minus40_is_sole_literal_in_image"])
        self.assertFalse(rd["wd_v5_minus40_struct_field_proved"])
        self.assertEqual(rd["spectral_helper_0x0bf29c_role"], "synthetic_3_harmonic_test_generator")
        self.assertEqual(rd["sigproc_hr_main_added_or_removed_floats"], 0)
        self.assertEqual(rd["hr_extractor_added_floats"], [])
        hv = rd["high_vfp_outside_sigproc"]
        self.assertEqual(
            hv["heartkey_excluded"] + hv["newlib_libm_dtoa"] + hv["pre_0xa7000"] + hv["other_0xc65_0xe20"],
            hv["total"],
        )
        cs = rd["cross_sensor_consistency_2_5m"]
        self.assertEqual(cs["hr0_with_nonempty_rr"], 0)
        self.assertGreater(cs["hr_alt_diff_ge10_with_b5_1"] / cs["hr_alt_diff_ge10"], 0.90)
        ps = rd["psnr_ablation_irls_valid_ne_neg128"]
        self.assertLess(ps["delta_psnrA"], 0.0)
        self.assertLess(ps["day_clustered_95ci"][1], 0.0)
        self.assertFalse(ps["promoted_to_production"])
        ma = rd["motionless_awake_vs_sleep2"]
        self.assertFalse(ma["clinical_psg_ground_truth"])
        self.assertAlmostEqual(ma["auc_neg_skin_temp"][0], ma["auc_neg_skin_temp"][1], delta=0.01)


if __name__ == "__main__":
    unittest.main()
