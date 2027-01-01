from collections import Counter
import unittest

from whoop.reference_ipa_realtime_steps import (
    PREFIX, IPA_SHA, inspect_realtime_steps, count_realtime_steps_shape,
    verify_reference_windows, realtime_steps_metadata,
)


def packet(step=1234, body=0xA5, packet_type=41):
    return PREFIX.pack(packet_type, 7, 0x12345678, 0x87654321,
                       0xBEEF, step, body, 0x12345678, 0xFEDCBA98) + b'\xCC'


class ReferenceIPARealtimeStepsTests(unittest.TestCase):
    def test_fixed_prefix_and_raw_fields(self):
        self.assertEqual(PREFIX.size, 23)
        p = inspect_realtime_steps(packet())
        self.assertEqual((p.packet_type, p.revision_raw, p.sequence_raw),
                         (41, 7, 0x12345678))
        self.assertEqual((p.epoch_low_raw, p.epoch_high_raw), (0x87654321, 0xBEEF))
        self.assertEqual((p.step_count_raw, p.on_off_body_raw), (1234, 0xA5))
        self.assertEqual((p.reserved1_raw, p.reserved2_raw, p.padding_raw),
                         (0x12345678, 0xFEDCBA98, b'\xCC'))

    def test_raw_extremes_and_no_status_inference(self):
        for steps in (0, 65535):
            for status in range(256):
                p = inspect_realtime_steps(packet(steps, status))
                self.assertEqual((p.step_count_raw, p.on_off_body_raw), (steps, status))

    def test_reject_different_shapes_and_routes(self):
        good = packet()
        for data in (b'', good[:-1], good + b'\0', good + b'\0' * 4,
                     packet(packet_type=43), packet(packet_type=47)):
            self.assertIsNone(inspect_realtime_steps(data))

    def test_counts_and_no_revision_confusion(self):
        c = Counter()
        for data in (packet(), b'\x29', b'\x2f\x29', packet(packet_type=51), b''):
            count_realtime_steps_shape(data, c)
        self.assertEqual(c, {'ipa_realtime_steps_type41_observations': 2,
                             'ipa_realtime_steps_type41_writer_shape_match': 1,
                             'ipa_realtime_steps_type41_other_shape': 1})

    def test_reference_gates(self):
        for trace in ('', f'program_sha256={IPA_SHA}\n'):
            with self.assertRaises(ValueError):
                verify_reference_windows(trace)
        m = realtime_steps_metadata()
        self.assertTrue(m['comparison_only'])
        for key in ('reader_offset_table_verified', 'physical_layout_verified',
                    'step_count_semantics_verified', 'on_off_body_values_verified',
                    'timestamp_units_verified', 'production_admission_changed',
                    'r24_equivalence_verified'):
            self.assertFalse(m[key])
