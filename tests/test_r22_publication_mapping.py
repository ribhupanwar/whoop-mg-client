import itertools
import unittest

from whoop.research_r22_config import project_publication_context
from whoop.r22_reference_policy import interpret_reference_r22_policy

MASTER = "enable_r22_packets"
SUPPRESS = "disable_pip_r26_packets"


class PublicationMappingTests(unittest.TestCase):
    def test_all_policy_and_prepared_byte_combinations(self):
        for master, suppress, prepared in itertools.product((None, 0, 1, 2), (None, 0, 1, 2), (None, 0, 1, 255)):
            report = project_publication_context({MASTER: master, SUPPRESS: suppress}, prepared)
            r22 = None if master is None else master == 1
            r26 = None if suppress is None else suppress != 1
            gate = False if r26 is False or prepared == 0 else None if r26 is None or prepared is None else True
            self.assertEqual(report["conditional_context_byte_0x7d"], None if r22 is None else int(r22))
            self.assertEqual(report["conditional_context_byte_0x7e"], None if r26 is None else int(r26))
            self.assertIs(report["conditional_r22_local_dispatch_gate"], r22)
            self.assertIs(report["conditional_r26_context_permits_dispatch"], r26)
            self.assertIs(report["conditional_r26_local_dispatch_gate"], gate)
            self.assertEqual(report["reference_context_refresh_event_raw"], 0x1A)
            self.assertTrue(report["static_named_publication_mapping_verified"])
            self.assertFalse(report["runtime_context_refreshed_verified"])
            self.assertFalse(report["publication_context_mapping_verified"])
            self.assertFalse(report["capture_firmware_equivalence_verified"])
            self.assertFalse(report["effective_emission_verified"])

    def test_invalid_and_missing_policy_are_not_read_failures(self):
        for invalid in (True, False, "1", 3, -1, 1.0, None):
            report = project_publication_context({MASTER: invalid, SUPPRESS: invalid})
            self.assertIsNone(report["conditional_context_byte_0x7d"])
            self.assertIsNone(report["conditional_context_byte_0x7e"])
            self.assertIsNone(report["conditional_r26_local_dispatch_gate"])

    def test_prepared_byte_must_be_raw_and_explicit(self):
        for invalid in (True, -1, 256, "1", 1.0):
            with self.assertRaises(ValueError):
                project_publication_context({MASTER: 1, SUPPRESS: 2}, invalid)
        report = project_publication_context({MASTER: 1, SUPPRESS: 2, "enable_r22_v5_packets": 1})
        self.assertTrue(report["conditional_r26_context_permits_dispatch"])
        self.assertIsNone(report["conditional_r26_local_dispatch_gate"])
        self.assertFalse(report["prepared_record_flag_supplied"])

    def test_get_projection_keeps_processing_separate_from_dispatch(self):
        readings = {MASTER: {"status": "readback", "stored_policy": 1},
                    SUPPRESS: {"status": "readback", "stored_policy": 1},
                    "enable_r22_v5_packets": {"status": "readback", "stored_policy": 1},
                    "enable_r22_v8_packets": {"status": "readback", "stored_policy": 1}}
        report = interpret_reference_r22_policy(readings)
        self.assertTrue(report["reference_5041_preparation_projection"]["conditional_processing_branch_permitted"])
        pub = report["reference_5041_publication_projection"]
        self.assertTrue(pub["conditional_r22_local_dispatch_gate"])
        self.assertFalse(pub["conditional_r26_local_dispatch_gate"])
        self.assertFalse(pub["v8_read_by_inspected_publication_writers"])
        self.assertFalse(report["v8_selector_semantics_verified"])
        self.assertFalse(report["effective_emission_verified"])

    def test_unqualified_get_remains_unknown(self):
        for status in ("timeout", "key_mismatch", "uncorrelated", "firmware_refused"):
            report = interpret_reference_r22_policy({MASTER: {"status": status, "stored_policy": 1},
                                                     SUPPRESS: {"status": status, "stored_policy": 2}})
            pub = report["reference_5041_publication_projection"]
            self.assertIsNone(pub["conditional_context_byte_0x7d"])
            self.assertIsNone(pub["conditional_context_byte_0x7e"])


if __name__ == "__main__":
    unittest.main()
