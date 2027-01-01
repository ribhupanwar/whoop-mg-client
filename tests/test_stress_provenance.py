"""Unit tests for read-only legacy StressEngineV2 provenance classification."""

import unittest

from whoop.accuracy.stress_provenance import classify_persisted_stress_minute


class StressProvenanceTests(unittest.TestCase):
    def test_legacy_v1_hrv_ema_conflation_detected(self):
        row = {
            "method": "HRV (RMSSD lnRMSSD deviation)",
            "source": "historical v18",
            "estimated": True,
            "rrBeats": 59,
            "measuredDurationSeconds": 60,
            "provenance": "HRV RMSSD from 59 NN beats; deviation 0.1 SD below personal median; 3-min EMA smoothed",
        }
        res = classify_persisted_stress_minute(row, model_version=1)
        self.assertEqual(res.category, "hrv_measured_legacy_ema_flag")
        self.assertTrue(res.likely_ema_conflated)
        self.assertTrue(res.needs_versioned_recompute)
        self.assertTrue(res.rr_present)
        self.assertFalse(res.is_hr_only_fallback)

    def test_live_provisional_estimated_without_ema_is_not_conflated(self):
        row = {
            "method": "HRV (RMSSD lnRMSSD deviation)",
            "source": "live Type-40",
            "estimated": True,
            "rrBeats": 45,
            "measuredDurationSeconds": 0,
            "provenance": "provisional live estimate",
        }
        res = classify_persisted_stress_minute(row, model_version=1)
        self.assertEqual(res.category, "provisional_or_estimated")
        self.assertFalse(res.likely_ema_conflated)
        self.assertFalse(res.needs_versioned_recompute)

    def test_model_version_2_estimated_is_respected(self):
        row = {
            "method": "HRV (RMSSD lnRMSSD deviation)",
            "source": "historical v18",
            "estimated": True,
            "rrBeats": 50,
            "measuredDurationSeconds": 60,
            "provenance": "HRV RMSSD from 50 NN beats; 3-min EMA smoothed",
        }
        res = classify_persisted_stress_minute(row, model_version=2)
        self.assertFalse(res.likely_ema_conflated)
        self.assertEqual(res.category, "provisional_or_estimated")

    def test_hr_only_rr_present_vs_zero_rr_distinguished(self):
        with_rr = {
            "method": "HR-only (quiet-awake HR deviation)",
            "source": "historical v18",
            "estimated": True,
            "rrBeats": 29,
            "measuredDurationSeconds": 60,
            "provenance": "HR-only fallback; 80 bpm vs quiet-awake median 65 bpm; 3-min EMA smoothed",
        }
        no_rr = {
            "method": "HR-only (quiet-awake HR deviation)",
            "source": "none",
            "estimated": False,
            "rrBeats": 0,
            "measuredDurationSeconds": 60,
            "provenance": "HR-only (no RR); 80 bpm vs quiet-awake median 65 bpm",
        }
        r1 = classify_persisted_stress_minute(with_rr, model_version=1)
        r2 = classify_persisted_stress_minute(no_rr, model_version=1)
        self.assertEqual(r1.category, "hr_only_rr_present_legacy_ema_flag")
        self.assertTrue(r1.rr_present)
        self.assertEqual(r2.category, "hr_only_no_rr")
        self.assertFalse(r2.rr_present)
        self.assertFalse(r2.likely_ema_conflated)

    def test_unavailable_legacy_ema_flag(self):
        row = {
            "method": "unavailable",
            "source": "none",
            "estimated": True,
            "rrBeats": 0,
            "measuredDurationSeconds": 0,
            "provenance": "band off wrist; no stress measured; 3-min EMA smoothed",
        }
        res = classify_persisted_stress_minute(row, model_version=1)
        self.assertEqual(res.category, "unavailable_legacy_ema_flag")
        self.assertTrue(res.likely_ema_conflated)


if __name__ == "__main__":
    unittest.main()
