"""Wire-level diagnostic quality evidence, not an HR/SpO2 admission gate."""
import json
import pathlib
import struct
import unittest
from dataclasses import replace

from whoop.accuracy.quality import SensorQualityMonitor, pdaf_hr_sigma_bpm, pdaf_uncertainty_tier
from whoop.records import decode_v18


def packet(second, q, psnr, motion, words, *, hr=120, alternate=0, flags=0, index=None):
    raw = bytearray(112)
    raw[:3] = bytes((0x2F, 18, 0x80))
    struct.pack_into("<IIH", raw, 3, second if index is None else index, 1_800_000_000 + second, 0)
    raw[14], raw[15] = hr, 1
    struct.pack_into("<H", raw, 16, 500)
    raw[28], raw[29], raw[32] = flags, alternate, q
    struct.pack_into("<ffff", raw, 33, motion, 0., -1., 0.)
    struct.pack_into("<hHHH", raw, 65, 3400, *words)
    raw[100] = raw[101] = psnr % 256
    decoded = decode_v18(bytes(raw))
    assert decoded is not None
    return decoded


class R18DiagnosticQualityTests(unittest.TestCase):
    def test_mutually_exclusive_quality_and_independent_saturation(self):
        known = (0x50, 0x51, 0x52)
        no_sat_qualification = (0x50, 0x0C01, 0x0C06)
        cases = [
            ("old contradiction", 40, 3, .20, known, 120, 0, 60, 0, 60, 0, 0),
            ("pSNR conflict with raw quality", 200, 3, .20, no_sat_qualification, 120, 0, 60, 0, 0, 0, 60),
            ("clean control", 255, 35, .01, known, 120, 60, 0, 0, 60, 0, 0),
            ("saturated control", 255, 35, .20, (0x4050, 0x51, 0x52), 120, 0, 60, 0, 0, 60, 0),
            ("quiet poor quality", 40, 3, .01, known, 120, 0, 0, 60, 60, 0, 0),
            ("unknown saturation", 255, 35, .01, no_sat_qualification, 120, 0, 0, 60, 0, 0, 60),
            ("ambiguous signed floor", 255, -128, .01, known, 120, 0, 0, 60, 60, 0, 0),
            ("off-wrist", 255, 35, .01, known, 0, 0, 0, 60, 60, 0, 0),
        ]
        for name, q, p, motion, words, hr, good, contaminated, other, non_sat, sat, unknown_sat in cases:
            with self.subTest(name=name):
                rows = [packet(i, q, p, motion, words, hr=hr) for i in range(60)]
                report = SensorQualityMonitor().assess_samples(rows)
                self.assertEqual(report.reliable_optical_seconds, good)
                self.assertEqual(report.motion_contaminated_optical_seconds, contaminated)
                self.assertEqual(report.optical_unqualified_seconds, other)
                self.assertEqual(report.optical_non_saturated_seconds, non_sat)
                self.assertEqual(report.optical_saturated_count, sat)
                self.assertEqual(report.optical_saturation_unknown_seconds, unknown_sat)
                self.assertEqual(report.optical_assessed_seconds, 60)
                self.assertEqual(good + contaminated + other, 60)
                self.assertEqual(non_sat + sat + unknown_sat, 60)

    def test_replays_and_missing_motion_do_not_manufacture_quality(self):
        good = packet(0, 255, 35, .01, (0x50, 0x51, 0x52), index=4)
        stale_bad = packet(0, 40, 3, .20, (0x50, 0x51, 0x52), index=3)
        missing_motion = replace(packet(1, 255, 35, .01, (0x50, 0x51, 0x52)), dynamic_accel_g=None)
        for rows in ([good, good, stale_bad, missing_motion], [stale_bad, good, missing_motion, good]):
            with self.subTest(order=rows[0].header.record_index):
                result = SensorQualityMonitor().assess_samples(rows)
                self.assertEqual(result.total_samples, 4)  # unrelated packet coverage unchanged
                self.assertEqual(result.optical_assessed_seconds, 2)
                self.assertEqual(result.reliable_optical_seconds, 1)
                self.assertEqual(result.motion_contaminated_optical_seconds, 0)
                self.assertEqual(result.optical_unqualified_seconds, 1)

    def test_alternate_hr_is_raw_and_never_fills_primary_hr(self):
        known = (0x50, 0x51, 0x52)
        for primary in (0, 75):
            for flags in (0, 128):
                row = packet(0, 255, -128, .01, known, hr=primary, alternate=120, flags=flags)
                self.assertEqual(row.heart_rate_alt, 120)
                self.assertEqual(row.heart_rate, primary)
                self.assertEqual(row.wearing, primary != 0)
                self.assertEqual(row.psnr_a, -128)
                self.assertIsNone(row.available_psnr_a)

    def test_signal_quality_log_variance_diagnostics_are_non_gating(self):
        known = (0x50, 0x51, 0x52)
        rows = []
        for i in range(60):
            lv = -5.8 if i < 36 else (-5.2 if i == 36 else -4.0)
            rows.append(replace(packet(i, 255, 35, .01, known, hr=65), signal_quality_log_variance=lv))
        # Add duplicate unix with lower recordIndex and a non-finite sample (ignored).
        stale_dup = replace(packet(0, 255, 35, .01, known, hr=65, index=999), signal_quality_log_variance=-1.0)
        missing_lv = replace(packet(60, 255, 35, .01, known, hr=65), signal_quality_log_variance=None)
        nan_lv = replace(packet(61, 255, 35, .01, known, hr=65), signal_quality_log_variance=float("nan"))
        report = SensorQualityMonitor().assess_samples(rows + [stale_dup, missing_lv, nan_lv])
        # Duplicate second 0 resolves deterministically by canonical_by_unix; NaN/None excluded.
        self.assertEqual(report.signal_quality_log_variance_assessed_seconds, 60)
        self.assertEqual(report.signal_quality_log_variance_elevated_seconds, 25)  # dup 0 + 36..59
        self.assertAlmostEqual(report.signal_quality_log_variance_threshold, -5.2)
        self.assertIsNotNone(report.signal_quality_log_variance_median)
        # Non-gating: status remains VALID and issues do not add a log-variance failure.
        self.assertEqual(report.status.value, "VALID")
        self.assertFalse(any("log_variance" in issue.lower() for issue in report.issues))

    def test_signal_quality_log_variance_missing_reports_none(self):
        known = (0x50, 0x51, 0x52)
        rows = [replace(packet(i, 255, 35, .01, known, hr=65), signal_quality_log_variance=None) for i in range(60)]
        report = SensorQualityMonitor().assess_samples(rows)
        self.assertIsNone(report.signal_quality_log_variance_median)
        self.assertEqual(report.signal_quality_log_variance_assessed_seconds, 0)
        self.assertEqual(report.signal_quality_log_variance_elevated_seconds, 0)
        self.assertIsNone(report.pdaf_hr_sigma_bpm_median)

    def test_pdaf_hr_sigma_bpm_firmware_formula_and_guards(self):
        # 50.41.1.0 trace: ln(pdaf_filter.variance [Hz^2]); sigma_bpm = 60 * exp(lv / 2).
        self.assertAlmostEqual(pdaf_hr_sigma_bpm(-5.2), 4.456, places=3)
        self.assertAlmostEqual(pdaf_hr_sigma_bpm(0.0), 60.0, places=3)
        self.assertIsNone(pdaf_hr_sigma_bpm(None))
        self.assertIsNone(pdaf_hr_sigma_bpm(float("nan")))
        self.assertIsNone(pdaf_hr_sigma_bpm(float("inf")))
        self.assertIsNone(pdaf_hr_sigma_bpm(25.0))
        self.assertIsNone(pdaf_hr_sigma_bpm(-25.0))

    def test_pdaf_uncertainty_tier_matches_v4_cross_stream_fixture(self):
        self.assertEqual(pdaf_uncertainty_tier(-5.25), "calibrated_band")
        self.assertEqual(pdaf_uncertainty_tier(-5.2), "calibrated_band")
        self.assertEqual(pdaf_uncertainty_tier(-4.9), "elevated_dispersion")
        self.assertEqual(pdaf_uncertainty_tier(-4.5), "elevated_dispersion")
        self.assertEqual(pdaf_uncertainty_tier(-4.0), "high_dispersion")
        self.assertEqual(pdaf_uncertainty_tier(-3.5), "high_dispersion")
        self.assertEqual(pdaf_uncertainty_tier(-2.0), "multimodal_jump_risk")
        self.assertIsNone(pdaf_uncertainty_tier(None))
        self.assertIsNone(pdaf_uncertainty_tier(float("nan")))
        self.assertIsNone(pdaf_uncertainty_tier(25.0))

        fixture = pathlib.Path(__file__).resolve().parents[1] / "tools" / "research" / "v4_pdaf_independent_fixtures.json"
        data = json.loads(fixture.read_text(encoding="utf-8"))
        tiers = data["type40_live_rr_cross_stream"]["tiers"]
        self.assertEqual(
            list(tiers.keys()),
            ["calibrated_band", "elevated_dispersion", "high_dispersion", "multimodal_jump_risk"],
        )
        # Monotonic empirical RMSE & >10 bpm rate across tiers.
        rmses = [tiers[k]["rmse_bpm"] for k in tiers]
        self.assertEqual(rmses, sorted(rmses))
        self.assertEqual(sum(tiers[k]["n"] for k in tiers), data["type40_live_rr_cross_stream"]["matched_with_r18_sq"])

    def test_strap_fit_state_raw_and_state2_cardiac_flag_parity(self):
        # 50.41.1.0 trace: 0x58c86->0x58d02->0x4f408 packs STRAP_FIT_DETECTOR (0..3)
        # into inner[73] bits 2..3; state==2 sets inner[25] bit 3 (0x08).
        for fit in (0, 1, 2, 3):
            raw = bytearray(112)
            raw[:3] = bytes((0x2F, 18, 0x80))
            struct.pack_into("<IIH", raw, 3, fit, 1_800_000_000 + fit, 0)
            raw[14] = 80
            raw[25] = 0x08 if fit == 2 else 0x00
            raw[73] = (fit << 2) & 0x0C
            sample = decode_v18(bytes(raw))
            self.assertIsNotNone(sample)
            self.assertEqual(sample.strap_fit_state_raw, fit)
            self.assertEqual(sample.strap_fit_state2_flag, fit == 2)

    def test_v6_wrist_fit_cardiac_fixture_invariants(self):
        import json
        from pathlib import Path

        path = Path(__file__).resolve().parents[1] / "tools" / "research" / "v6_wrist_fit_cardiac_fixtures.json"
        data = json.loads(path.read_text(encoding="utf-8"))
        self.assertFalse(data["binary_equivalence_assumed"])
        self.assertFalse(data["strap_fit_detector_spec"]["loose_tight_labels_assigned"])
        totals = data["archive_totals"]
        self.assertEqual(sum(totals["fit_state_counts"].values()), totals["total_r18_rows"])
        self.assertEqual(totals["fit2_equals_inner25_bit3"]["match"], totals["total_r18_rows"])
        self.assertEqual(totals["fit2_equals_inner25_bit3"]["mismatch"], 0)
        self.assertEqual(data["inner25_cardiac_flags_bits"]["3"]["n"], totals["fit_state_counts"]["2"])
        self.assertEqual(data["inner25_cardiac_flags_bits"]["1"]["n"], 0)
        self.assertEqual(data["inner25_cardiac_flags_bits"]["2"]["n"], 0)
        # Bit 7 paradox: high RR coverage (>60%) yet >15 bpm HR-RR MAE and >5 bpm median divergence.
        b7 = data["inner25_cardiac_flags_bits"]["7"]
        b7d = data["inner25_bit7_detail"]
        self.assertGreater(b7["rr_cov_pct"], 60.0)
        self.assertGreater(b7["hr_rr_mae_bpm"], 15.0)
        self.assertGreater(abs(b7d["hr_med_bpm"] - b7d["rr_hr_med_bpm"]), 5.0)

    def test_v7_r26_channel_state_fixture_invariants(self):
        import json
        from pathlib import Path

        path = Path(__file__).resolve().parents[1] / "tools" / "research" / "v7_r26_channel_state_fixtures.json"
        data = json.loads(path.read_text(encoding="utf-8"))
        self.assertFalse(data["binary_equivalence_assumed"])
        self.assertEqual(data["r26_layout_verified"]["channel_state_u16_offset"], 71)
        tbl = data["r26_motion_b73_morphology_table"]
        self.assertEqual(sum(tbl.values()), data["r26_layout_verified"]["total_valid_rows"])
        self.assertEqual(tbl["mot_le_003_b73_0_mp_0"], 0)
        self.assertGreater(tbl["mot_le_003_b73_0_mp_1"], 20_000)
        link = data["r26_b73_vs_r18_inner25_bit0"]
        self.assertEqual(link["match"] + link["mismatch"], link["matched_pairs"])
        self.assertGreater(link["match"] / link["matched_pairs"], 0.9999)
        self.assertTrue(data["r18_serializer_tail_5041"]["inner102_104_hardcoded_zero"])
        self.assertTrue(data["r18_serializer_tail_5041"]["inner109_111_hardcoded_zero"])

    def test_v8_cardiac_flags_and_fft_bit7_fixture_invariants(self):
        import json
        from pathlib import Path

        path = Path(__file__).resolve().parents[1] / "tools" / "research" / "v8_cardiac_flags_fixtures.json"
        data = json.loads(path.read_text(encoding="utf-8"))
        self.assertFalse(data["binary_equivalence_assumed"])
        self.assertAlmostEqual(
            data["fft_spec"]["sample_rate_hz"] * 60.0 / data["fft_spec"]["points"],
            data["fft_spec"]["bin_width_bpm"],
            places=9,
        )
        b7 = data["inner25_bit7_archive_forensic"]
        ctrl = b7["control_low_motion_good_sq"]
        # Bit 7 fires when |HR - FFT_2048_peak| > 10 bpm; empirical median |HR - RR_HR| is >10 bpm and >5x control.
        self.assertGreater(b7["abs_med_bpm"], 10.0)
        self.assertGreater(b7["abs_mean_bpm"], ctrl["abs_mean_bpm"] * 5.0)
        self.assertGreater(b7["rr_cv_p75"], ctrl["rr_cv_p75"] * 4.0)
        self.assertEqual(data["inner29_clamp_spec"]["min_bpm"], 30.0)
        self.assertEqual(data["inner29_clamp_spec"]["max_bpm"], 210.0)

    def test_v9_spectral_burst_and_sleepflag_fixture_invariants(self):
        import json
        from pathlib import Path

        path = Path(__file__).resolve().parents[1] / "tools" / "research" / "v9_spectral_burst_and_aux_fixtures.json"
        data = json.loads(path.read_text(encoding="utf-8"))
        self.assertFalse(data["binary_equivalence_assumed"])
        tail = data["live_archive_400k_tail"]
        self.assertEqual(sum(tail["inner27_bits5_6_equals_sleep_state_exact"].values()), tail["n_aux12_rows"])
        self.assertTrue(tail["inner27_bit7_all_runs_1s"])
        self.assertEqual(tail["inner30_nonzero_count"], 0)
        self.assertEqual(tail["inner31_nonzero_count"], 0)
        lags = data["inner26_lag_mae_inside_bursts"]
        # Exact 5-byte stride: lag 5 MAE and median must be sharply lower than lags 1..4 and 6..9.
        self.assertLess(lags["5"]["mae"], min(lags[str(k)]["mae"] for k in (1, 2, 3, 4, 6, 7, 8, 9)) / 4.0)
        self.assertLess(lags["5"]["med"], 5.0)
        self.assertLess(lags["10"]["mae"], lags["5"]["mae"] * 2.0)

if __name__ == "__main__":
    unittest.main()

