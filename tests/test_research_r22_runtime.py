import itertools
import unittest

from whoop import research_r22_runtime as runtime
from whoop import research_pip_startup as startup
from tests.test_research_pip_startup import fixture


class R22RuntimeTests(unittest.TestCase):
    def test_actual_observed_startup_literal_ranges(self):
        image = fixture(copy_source=0x1E7424, copy_start=0x10060000,
                        copy_end=0x1006950C, zero_start=0x10069510, zero_end=0x10121B5C)
        report = startup._inspect(image)
        a, b, ring = report["targets"]
        self.assertEqual(a["known_bytes_after_shown_loops"], 384)
        self.assertEqual(b["known_bytes_after_shown_loops"], 384)
        self.assertEqual(a["status"], "all_zero_after_shown_loops")
        self.assertEqual(b["status"], "all_zero_after_shown_loops")
        self.assertFalse(a["initial_state_at_model_call_verified"])
        self.assertFalse(b["initial_state_at_model_call_verified"])
        self.assertEqual(ring["zero_overlap_bytes"], 4900)
        self.assertEqual(ring["status"], "all_zero_after_shown_loops")
        self.assertFalse(ring["initial_state_at_model_call_verified"])

    def test_all_nonzero_boolean_combinations(self):
        # 3**8 raw-value combinations, including noncanonical nonzero bytes.
        for flags in itertools.product((0, 1, 255), repeat=8):
            expected = None
            if flags[0]:
                expected = next((tag for tag, index in ((9, 6), (6, 5), (5, 4), (4, 3), (3, 2), (2, 1))
                                 if flags[index] != 0), 1)
            for state in (0, 1, 2, 255):
                report = runtime.reference_internal_snapshot(bytes(flags), state)
                self.assertEqual(report["r22_preparation_preference"], expected)
                self.assertEqual(report["processing_branch_permitted"], not (flags[7] and not flags[4]))
                self.assertEqual(report["r26_selected_record_copy_branch"],
                                 (not (flags[7] and not flags[4])) and state == 1)
                self.assertEqual(report["tag5_writer_or_fallback_candidate"],
                                 (5 if state == 1 else 4) if expected == 5 else None)
                self.assertFalse(report["persistent_policy_mapping_verified"])
                self.assertFalse(report["publication_verified"])

    def test_master_and_processing_are_independent(self):
        report = runtime.reference_internal_snapshot(bytes(8), 1)
        self.assertIsNone(report["r22_preparation_preference"])
        self.assertTrue(report["r26_selected_record_copy_branch"])
        # Suppression byte set, tag 4 selected; does not imply ring processing.
        report = runtime.reference_internal_snapshot(bytes((1, 0, 0, 1, 0, 0, 0, 1)), 1)
        self.assertEqual(report["r22_preparation_preference"], 4)
        self.assertFalse(report["processing_branch_permitted"])
        # Shared tag-5 flag overrides the processing suppression branch.
        report = runtime.reference_internal_snapshot(bytes((1, 0, 0, 0, 1, 0, 0, 1)), 0)
        self.assertTrue(report["processing_branch_permitted"])
        self.assertEqual(report["tag5_writer_or_fallback_candidate"], 4)

    def test_exact_raw_gap_boundary_and_signed_wrap(self):
        threshold = runtime.FULL_RESET_THRESHOLD_RAW
        self.assertFalse(runtime.full_reset_gap_condition(threshold, 0))
        self.assertTrue(runtime.full_reset_gap_condition(threshold + 1, 0))
        self.assertFalse(runtime.full_reset_gap_condition(0, 1))
        self.assertTrue(runtime.full_reset_gap_condition(threshold, (1 << 64) - 1))
        self.assertFalse(runtime.full_reset_gap_condition(1 << 63, 0))
        self.assertTrue(runtime.full_reset_gap_condition((1 << 63) - 1, 0))

    def test_full_and_partial_reset_write_sets(self):
        original = bytes([0xA5]) * runtime.RING_BYTES
        full = runtime.reference_reset_effect(original, full=True)
        partial = runtime.reference_reset_effect(original, full=False)
        self.assertEqual(full, bytes(6) + b"\x38\x04" + bytes(runtime.RING_BYTES - 8))
        self.assertEqual(partial, original[:4] + b"\0" + original[5:6] + b"\0\0" + original[8:])
        self.assertEqual(original, bytes([0xA5]) * runtime.RING_BYTES)

    def test_fail_closed_for_unqualified_inputs(self):
        for flags, state in ((b"", 0), (bytes(9), 0), (bytes(8), True), (bytes(8), 256), (bytes(8), -1)):
            with self.assertRaises(ValueError):
                runtime.reference_internal_snapshot(flags, state)
        for a, b in ((-1, 0), (0, 1 << 64), (True, 0)):
            with self.assertRaises(ValueError):
                runtime.full_reset_gap_condition(a, b)
        with self.assertRaises(ValueError):
            runtime.reference_reset_effect(b"", full=True)
        with self.assertRaises(ValueError):
            runtime.reference_reset_effect(bytes(runtime.RING_BYTES), full=1)


if __name__ == "__main__":
    unittest.main()
