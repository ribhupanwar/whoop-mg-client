from itertools import product
import unittest

from whoop.reference_r22_policy import (
    POLICIES, reference_body_writer_entry, reference_emission_gates,
    reference_policy_metadata,
)


class ReferenceR22PolicyTests(unittest.TestCase):
    def test_emission_truth_table(self):
        for master, disable in product((None, 0, 1, 2, 3), repeat=2):
            gates = reference_emission_gates(master, disable)
            self.assertEqual(gates.r22_gate, master == 1)
            self.assertEqual(gates.r26_gate, disable != 1)

    def test_complete_body_boolean_combinations(self):
        keys = (1, 2, 3, 4, 5, 6, 8)
        for bits in product((1, 2), repeat=7):
            reads = dict(zip(keys, bits))
            expected = None
            if reads[1] == 1:
                priority = [i for i in (8, 6, 5, 4, 3, 2) if reads[i] == 1]
                winner = priority[0] if priority else 1
                expected = 'tag9_queue' if winner == 8 else f'tag{winner}'
            self.assertEqual(reference_body_writer_entry(reads), expected)

    def test_owner_observed_policy_pattern_and_independence(self):
        baseline = {1: 2, 2: 2, 3: 2, 4: 1, 5: 2, 6: 2, 7: 2, 8: 2}
        self.assertIsNone(reference_body_writer_entry(baseline))
        self.assertEqual(reference_body_writer_entry({**baseline, 1: 1}), 'tag4')
        self.assertEqual(reference_body_writer_entry({**baseline, 1: 1, 7: 1}), 'tag4')
        self.assertTrue(reference_emission_gates(1, 2).r22_gate)
        self.assertIsNone(reference_body_writer_entry(baseline))

    def test_explicit_failure_and_missing_are_different(self):
        reads = dict.fromkeys((1, 2, 3, 4, 5, 6, 8), None)
        self.assertIsNone(reference_body_writer_entry(reads))
        self.assertEqual(reference_body_writer_entry({**reads, 1: 1}), 'tag1')
        with self.assertRaises(ValueError):
            reference_body_writer_entry({1: 1})
        for bad in (True, -1, 4, '1', 1.0):
            with self.assertRaises(ValueError):
                reference_emission_gates(bad, 2)

    def test_metadata_stays_reference_only(self):
        meta = reference_policy_metadata()
        for index, p in POLICIES.items():
            self.assertEqual(p.table_offset, 0x167100 + 40 * index)
        self.assertEqual(POLICIES[7].bit_offset, 24)
        self.assertIsNone(POLICIES[7].body_flag_address)
        self.assertTrue(meta['reference_r22_emission_gate_mapping_verified'])
        self.assertFalse(meta['installed_firmware_equivalence_verified'])
        self.assertFalse(meta['physical_emission_verified'])
        self.assertFalse(meta['configuration_write_authorized'])
        self.assertFalse(meta['v8_writer_linkage_verified'])


if __name__ == '__main__':
    unittest.main()
