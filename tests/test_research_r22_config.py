import itertools
import unittest

from whoop.research_r22_config import (
    DESCRIPTOR_BASE, DESCRIPTOR_STRIDE, NAMED_FIELDS,
    project_preparation_flags, publication_branches,
)


class R22ConfigTests(unittest.TestCase):
    def test_descriptor_table_addresses(self):
        self.assertEqual([DESCRIPTOR_BASE + DESCRIPTOR_STRIDE * index for _, index, _ in NAMED_FIELDS],
                         [0x1B0128, 0x1B0150, 0x1B0178, 0x1B01A0, 0x1B01C8,
                          0x1B01F0, 0x1B0218, 0x1B0240, 0x1B0290])
        self.assertEqual([slot for _, _, slot in NAMED_FIELDS if slot is not None], list(range(8)))

    def test_all_nine_policy_combinations(self):
        for values in itertools.product((0, 1, 2), repeat=9):
            report = project_preparation_flags(dict(zip((key for key, _, _ in NAMED_FIELDS), values)))
            expected = [int(v == 1) for i, v in enumerate(values) if i != 6]
            self.assertEqual(report["conditional_flag_bytes"], expected)
            self.assertEqual(report["conditional_processing_branch_permitted"],
                             expected[7] == 0 or expected[4] == 1)
            self.assertFalse(report["effective_emission_verified"])
            self.assertFalse(report["runtime_policy_verified"])

    def test_missing_values_remain_unknown(self):
        report = project_preparation_flags({"enable_r22_packets": True, "enable_r22_v5_packets": "1"})
        self.assertEqual(report["conditional_flag_bytes"], [None] * 8)
        self.assertIsNone(report["conditional_processing_branch_permitted"])
        for suppression, override in itertools.product((None, 0, 1, 2), repeat=2):
            report = project_preparation_flags({"disable_pip_r26_packets": suppression,
                                                "enable_r22_v5_packets": override})
            expected = (True if suppression in (0, 2) or override == 1 else
                        False if suppression == 1 and override in (0, 2) else None)
            self.assertIs(report["conditional_processing_branch_permitted"], expected)

    def test_v8_is_not_a_tag9_slot(self):
        report = project_preparation_flags({"enable_r22_v8_packets": 1, "enable_r22_v9_packets": 2})
        self.assertEqual(report["v8_descriptor_id"], 7)
        self.assertFalse(report["v8_read_by_inspected_initializer"])
        self.assertEqual(report["conditional_flag_bytes"][6], 0)
        self.assertFalse(report["publication_context_mapping_verified"])

    def test_all_local_dispatch_gate_combinations(self):
        for r22, r26, prepared in itertools.product((None, 0, 1, 255), repeat=3):
            report = publication_branches(r22, r26, prepared)
            self.assertIs(report["r22_local_dispatch_gate"], None if r22 is None else bool(r22))
            expected = False if 0 in (r26, prepared) else None if None in (r26, prepared) else True
            self.assertIs(report["r26_local_dispatch_gate"], expected)
            self.assertFalse(report["effective_emission_verified"])
            self.assertFalse(report["publication_context_mapping_verified"])

    def test_invalid_raw_gate_values(self):
        for invalid in (True, -1, 256, "1", 1.0):
            for pos in range(3):
                values = [1, 1, 1]
                values[pos] = invalid
                with self.assertRaises(ValueError):
                    publication_branches(*values)


if __name__ == "__main__":
    unittest.main()
