import unittest

from whoop.r22_reference_policy import interpret_reference_r22_policy


class R22NamedProjectionIntegrationTests(unittest.TestCase):
    def test_get_only_report_separates_preparation_and_publication(self):
        readings = {"enable_r22_packets": {"status": "readback", "stored_policy": 2},
                    "enable_r22_v5_packets": {"status": "readback", "stored_policy": 1},
                    "disable_pip_r26_packets": {"status": "readback", "stored_policy": 1}}
        report = interpret_reference_r22_policy(readings)
        projected = report["reference_5041_preparation_projection"]
        self.assertFalse(report["reference_master_permits_preparation"])
        self.assertFalse(report["reference_r26_publication_permission"])
        self.assertTrue(projected["conditional_processing_branch_permitted"])
        self.assertEqual(projected["conditional_flag_bytes"], [0, None, None, None, 1, None, None, 1])
        self.assertFalse(projected["publication_context_mapping_verified"])
        self.assertFalse(report["effective_emission_verified"])

    def test_unqualified_get_does_not_populate_raw_flag(self):
        report = interpret_reference_r22_policy({"enable_r22_packets": {"status": "timeout", "stored_policy": 1}})
        self.assertEqual(report["reference_5041_preparation_projection"]["conditional_flag_bytes"], [None] * 8)
        self.assertIsNone(report["reference_5041_preparation_projection"]["conditional_processing_branch_permitted"])
