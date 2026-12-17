"""Reference-only policy tests; not physical activation or calibration proof."""
from itertools import product
import unittest

from whoop.r22_reference_policy import (
    MASTER_KEY, PIP_KEY, V8_KEY, PREFERENCE_ORDER, interpret_reference_r22_policy,
)


def reading(value):
    return {"status": "readback", "stored_policy": value}


def preference(version):
    return f"enable_r22_v{version}_packets"


class R22ReferencePolicyTests(unittest.TestCase):
    def test_all_master_and_priority_combinations(self):
        for master, *values in product((0, 1, 2), repeat=7):
            readings = {MASTER_KEY: reading(master), **{
                preference(version): reading(value)
                for version, value in zip(PREFERENCE_ORDER, values)}}
            report = interpret_reference_r22_policy(readings)
            selected = next((v for v, value in zip(PREFERENCE_ORDER, values) if value == 1), 1)
            self.assertEqual(report["reference_preference_if_master_permits"], selected)
            self.assertEqual(report["reference_master_gated_preference"], selected if master == 1 else None)
            self.assertEqual(report["reference_master_permits_preparation"], master == 1)
            self.assertFalse(report["runtime_policy_verified"])
            self.assertFalse(report["effective_emission_verified"])

    def test_observed_policy_shape_master_independent_of_v4(self):
        readings = {MASTER_KEY: reading(2), PIP_KEY: reading(2), V8_KEY: reading(2)}
        readings.update({preference(v): reading(1 if v == 4 else 2) for v in PREFERENCE_ORDER})
        report = interpret_reference_r22_policy(readings)
        self.assertEqual(report["reference_preference_if_master_permits"], 4)
        self.assertIsNone(report["reference_master_gated_preference"])
        self.assertEqual(report["reference_selection_status"], "reference_master_not_permitting")
        self.assertTrue(report["reference_r26_publication_permission"])
        self.assertIsNone(report["reference_fallback_tag_if_preparation_condition_fails"])

    def test_missing_higher_priority_is_not_assumed_false(self):
        readings = {MASTER_KEY: reading(1), preference(6): reading(1)}
        report = interpret_reference_r22_policy(readings)
        self.assertIsNone(report["reference_master_gated_preference"])
        self.assertEqual(report["reference_selection_status"], "higher_priority_unresolved")
        readings[preference(9)] = reading(2)
        report = interpret_reference_r22_policy(readings)
        self.assertEqual(report["reference_master_gated_preference"], 6)
        self.assertIsNone(report["reference_fallback_tag_if_preparation_condition_fails"])
        readings[preference(9)] = reading(1)
        self.assertEqual(interpret_reference_r22_policy(readings)["reference_master_gated_preference"], 9)

    def test_v8_remains_unmapped_and_r26_has_inverse_permission(self):
        for pip, v8 in product((0, 1, 2), repeat=2):
            readings = {MASTER_KEY: reading(1), PIP_KEY: reading(pip), V8_KEY: reading(v8),
                        **{preference(v): reading(2) for v in PREFERENCE_ORDER}}
            report = interpret_reference_r22_policy(readings)
            self.assertEqual(report["reference_master_gated_preference"], 1)
            self.assertEqual(report["reference_r26_publication_permission"], pip != 1)
            self.assertEqual(report["v8_readback_raw"], v8)
            self.assertFalse(report["v8_selector_semantics_verified"])
            self.assertEqual(PIP_KEY in report["zero_may_be_storage_fallback_keys"], pip == 0)
            self.assertEqual(V8_KEY in report["zero_may_be_storage_fallback_keys"], v8 == 0)

    def test_fallbacks_are_reference_only(self):
        for version, fallback in ((3, 2), (5, 4), (9, 4)):
            readings = {MASTER_KEY: reading(1), **{
                preference(v): reading(1 if v == version else 2) for v in PREFERENCE_ORDER}}
            report = interpret_reference_r22_policy(readings)
            self.assertEqual(report["reference_fallback_tag_if_preparation_condition_fails"], fallback)
            self.assertFalse(report["effective_emission_verified"])

    def test_invalid_and_unqualified_values_are_unknown(self):
        for invalid in (None, True, False, "1", 3, -1, 1.0):
            report = interpret_reference_r22_policy({MASTER_KEY: reading(invalid), PIP_KEY: reading(invalid)})
            self.assertIsNone(report["reference_master_permits_preparation"])
            self.assertIsNone(report["reference_r26_publication_permission"])
            self.assertEqual(report["reference_selection_status"], "master_unknown")
        for status in ("timeout", "key_mismatch", "uncorrelated", "firmware_refused"):
            report = interpret_reference_r22_policy({MASTER_KEY: {"status": status, "stored_policy": 1}})
            self.assertIsNone(report["reference_master_permits_preparation"])
        self.assertIsNone(interpret_reference_r22_policy({MASTER_KEY: 1})["reference_master_permits_preparation"])


if __name__ == "__main__":
    unittest.main()
