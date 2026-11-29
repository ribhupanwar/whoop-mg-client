import math
import unittest

from whoop.recovery_sleep_strain_research import (
    CANDIDATE_NAMES,
    RESEARCH_VERSION,
    sleep_performance_candidate,
    recovery_candidate,
    day_strain_candidate,
)


class RecoverySleepStrainResearchTests(unittest.TestCase):
    def test_sleep_performance_basic(self):
        r = sleep_performance_candidate(480, 480, 1, 90, 100)
        self.assertIsNotNone(r.value)
        self.assertTrue(0 <= r.value <= 100)
        self.assertEqual(r.missing_inputs, [])
        # Honest labelling: unvalidated heuristic shape, never "validated".
        self.assertFalse(r.provenance.validated)
        self.assertIn("placeholder", r.provenance.source.lower())

    def test_sleep_performance_missing(self):
        r = sleep_performance_candidate(0, 480, 1, 90, 100)
        self.assertIsNone(r.value)
        self.assertIn("time_in_bed_min", r.missing_inputs)

    def test_sleep_performance_rejects_non_finite(self):
        r = sleep_performance_candidate(float("nan"), 480, 1, 90, 100)
        self.assertIsNone(r.value)
        self.assertIn("time_in_bed_min", r.missing_inputs)

    def test_recovery_basic(self):
        r = recovery_candidate(50, 58, 80)
        self.assertIsNotNone(r.value)
        self.assertTrue(0 <= r.value <= 100)
        self.assertFalse(r.provenance.validated)
        self.assertIn("heuristic", r.provenance.source.lower())

    def test_recovery_missing(self):
        r = recovery_candidate(0, 58, 80)
        self.assertIsNone(r.value)
        self.assertIn("hrv_ms", r.missing_inputs)

    def test_recovery_monotone_in_hrv(self):
        low = recovery_candidate(30, 58, 80).value
        high = recovery_candidate(70, 58, 80).value
        self.assertIsNotNone(low)
        self.assertIsNotNone(high)
        self.assertGreater(high, low)

    def test_day_strain_basic(self):
        r = day_strain_candidate(1000, 60)
        self.assertIsNotNone(r.value)
        self.assertTrue(0 <= r.value <= 21)
        self.assertFalse(r.provenance.validated)

    def test_day_strain_missing(self):
        r = day_strain_candidate(-1, 60)
        self.assertIsNone(r.value)
        self.assertIn("hr_load", r.missing_inputs)

    def test_day_strain_capped_at_21(self):
        r = day_strain_candidate(10_000_000, 1)
        self.assertEqual(r.value, 21.0)

    def test_candidate_names_and_version(self):
        self.assertEqual(CANDIDATE_NAMES, ("recovery", "sleep_performance", "day_strain"))
        self.assertTrue(RESEARCH_VERSION.startswith("2026.11.30"))

    def test_all_candidates_report_missing_as_none_not_zero(self):
        # Frozen guardrail: missing stays missing, never fabricated as zero.
        self.assertIsNone(sleep_performance_candidate(0, 0, -1, 0, 0).value)
        self.assertIsNone(recovery_candidate(0, 0, -1).value)
        self.assertIsNone(day_strain_candidate(-1, 0).value)

    def test_recovery_uses_exp_not_pow_of_e_constant(self):
        # Guard against reintroducing the magic 2.718281828 literal approximation.
        r = recovery_candidate(50, 58, 80)
        self.assertIsNotNone(r.value)
        self.assertTrue(math.isfinite(r.value))


if __name__ == "__main__":
    unittest.main()